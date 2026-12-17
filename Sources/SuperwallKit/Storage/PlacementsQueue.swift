//
//  File.swift
//
//
//  Created by brian on 8/16/21.
//

import Foundation
import Combine

/// Sends n analytical events to the Superwall servers every 20 seconds, where n is defined by `maxEventCount`.
///
/// Events whose upload failed for a reason that can pass, such as no
/// connection, go back in the queue and are sent again with the next flush.
/// They're kept in memory only, so they're lost if the app quits first.
/// See ``EventsDelivery`` for which failures those are.
///
/// **Note**: this currently has a limit of 500 events per flush.
actor PlacementsQueue {
  /// Called with each step in sending the event: when its upload starts, and
  /// once with how it ended. Events dropped from the queue before they're sent
  /// end as failed without starting.
  typealias DeliveryHandler = @Sendable (EventUploadStep) -> Void

  private struct QueuedEvent {
    let data: JSON
    /// The user it was tracked for.
    let identity: EventIdentity?
    let onDelivery: DeliveryHandler?
    /// Whether it's still sent while the tracking behavior is `.none`.
    let isSentWhenTrackingIsOff: Bool
    /// Its place among the events queued, which it keeps when it goes back in
    /// the queue after a failed upload.
    let position: Int
    /// How many of its uploads have failed for now. One that never reached
    /// Superwall doesn't count.
    var failedUploadCount = 0
  }

  private let maxEventCount = 50
  /// How many uploads of an event can fail for now before it's dropped, so a
  /// request the servers keep failing on isn't sent to them all session.
  private let maxFailedUploadCount = 3
  /// The most events the queue holds once events whose upload failed are back
  /// in it. The oldest beyond that are dropped, so the queue can't grow without
  /// limit while there's no connection.
  private let maxQueuedEventCount: Int
  private var elements: [QueuedEvent] = []
  /// The position the next queued event gets.
  private var nextPosition = 0
  /// How many times the queue has been emptied because of the tracking
  /// behavior.
  private var discardCount = 0
  private var timer: Timer?
  private unowned let network: Network
  private var trackingBehavior: EventTrackingBehavior
  private let timerInterval: Double

  @MainActor
  private var resignActiveObserver: AnyCancellable?

  deinit {
    timer?.invalidate()
    timer = nil
  }

  init(
    network: Network,
    configManager: ConfigManager,
    maxQueuedEventCount: Int = 500
  ) {
    self.network = network
    self.maxQueuedEventCount = maxQueuedEventCount
    // Capture synchronously while configManager is guaranteed alive.
    self.trackingBehavior = configManager.options.eventTrackingBehavior
    switch configManager.options.networkEnvironment {
    case .release:
      self.timerInterval = 20.0
    default:
      self.timerInterval = 1.0
    }
    Task { [weak self] in
      await self?.setupTimer()
      await self?.addObserver()
    }
  }

  private func setupTimer() {
    let timer = Timer(
      timeInterval: timerInterval,
      repeats: true
    ) { [weak self] _ in
      guard let self = self else {
        return
      }
      Task {
        await self.flushInternal()
      }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .default)
  }

  @MainActor
  private func addObserver() async {
    resignActiveObserver = NotificationCenter.default
      .publisher(for: SystemInfo.applicationWillResignActiveNotification)
      .sink { [weak self] _ in
        Task {
          await self?.flushInternal()
        }
      }
  }

  /// Queues `data` for sending, or sends it now if the placement goes in a request
  /// of its own. Returns whether the tracking behavior allowed it.
  /// `onDelivery` is only called for events it allowed.
  ///
  /// - Parameter identity: The user the event was tracked for. It's sent as
  ///   theirs even if another user has replaced them by the time it's sent.
  @discardableResult
  func enqueue(
    data: JSON,
    from placement: Trackable,
    identity: EventIdentity? = nil,
    onDelivery: DeliveryHandler? = nil
  ) -> Bool {
    let isSentWhenTrackingIsOff = (placement as? TrackablePrivateEvent)?.isSentWhenTrackingIsOff == true
    if !isSentWhenTrackingIsOff,
      !trackingAllowed(from: placement) {
      return false
    }
    if placement.isSentInOwnRequest {
      let events = EventsRequest(events: [data])
      onDelivery?(.started)
      // Holds the network until the request is done: nothing is left in the queue
      // to say there's still something to send.
      Task { [network] in
        let delivery = await network.sendEvents(events: events, identity: identity)
        onDelivery?(.finished(delivery.result(at: 0)))
      }
      return true
    }
    elements.append(
      QueuedEvent(
        data: data,
        identity: identity,
        onDelivery: onDelivery,
        isSentWhenTrackingIsOff: isSentWhenTrackingIsOff,
        position: nextPosition
      )
    )
    nextPosition += 1
    return true
  }

  /// The names of the events waiting to be flushed. For tests.
  var queuedEventNames: [String] {
    elements.compactMap { $0.data["event_name"].string }
  }

  /// Empties the queue, apart from the events that are sent whatever the
  /// tracking behavior.
  private func discardQueuedEvents() {
    discardCount += 1
    let discarded = elements.filter { !$0.isSentWhenTrackingIsOff }
    elements.removeAll { !$0.isSentWhenTrackingIsOff }
    for event in discarded {
      event.onDelivery?(.finished(.failed))
    }
  }

  /// Puts events whose upload can be tried again back in the queue, in the
  /// order they were queued, to go with the next flush.
  ///
  /// Events with a delivery handler aren't kept: whoever tracked them is told
  /// the upload failed and decides whether to track them again.
  ///
  /// - Parameters:
  ///   - isFailedUpload: Whether the upload counts towards
  ///     `maxFailedUploadCount`. One that never reached Superwall doesn't.
  ///   - discardCountWhenSent: The `discardCount` when the events were taken
  ///     off the queue. If the queue has been emptied because of the tracking
  ///     behavior since, they'd have gone with it, so they're dropped.
  private func requeue(
    _ events: [QueuedEvent],
    isFailedUpload: Bool,
    discardCountWhenSent: Int
  ) {
    if discardCount != discardCountWhenSent {
      return
    }
    var keptEvents: [QueuedEvent] = []
    var droppedCount = 0
    for var event in events where event.onDelivery == nil {
      if isFailedUpload {
        event.failedUploadCount += 1
      }
      if event.failedUploadCount < maxFailedUploadCount {
        keptEvents.append(event)
      } else {
        droppedCount += 1
      }
    }
    elements = (keptEvents + elements).sorted { $0.position < $1.position }

    let overflow = elements.count - maxQueuedEventCount
    if overflow > 0 {
      let dropped = Array(elements.prefix(overflow))
      elements.removeFirst(overflow)
      for event in dropped {
        event.onDelivery?(.finished(.failed))
      }
      droppedCount += overflow
    }
    if droppedCount > 0 {
      Logger.debug(
        logLevel: .warn,
        scope: .network,
        message: "Dropped events that couldn't be sent",
        info: ["count": droppedCount]
      )
    }
  }

  func setTrackingBehavior(_ behavior: EventTrackingBehavior) {
    trackingBehavior = behavior
    if behavior != .all {
      discardQueuedEvents()
    }
  }

  private func trackingAllowed(from placement: Trackable) -> Bool {
    switch trackingBehavior {
    case .all:
      return true
    case .superwallOnly:
      if placement is InternalSuperwallEvent.TriggerFire
        || placement is InternalSuperwallEvent.UserAttributes
        || placement is UserInitiatedPlacement.Track {
        return false
      }
      return true
    case .none:
      return false
    }
  }

  func flushInternal(depth: Int = 10) {
    if trackingBehavior == .none {
      discardQueuedEvents()
    }

    var eventsToSend: [QueuedEvent] = []

    // A request names one user, so it stops at the first event that was
    // tracked for a different one. The rest go in the next request.
    let aliasId = elements.first?.identity?.aliasId
    while eventsToSend.count < maxEventCount,
      let next = elements.first,
      next.identity?.aliasId == aliasId {
      eventsToSend.append(elements.removeFirst())
    }

    if !eventsToSend.isEmpty {
      // Send to network
      let events = EventsRequest(events: eventsToSend.map { $0.data })
      let handlers = eventsToSend.map { $0.onDelivery }
      // An alias gets its app user ID once, so an event that has one has the
      // latest. Events don't always reach the queue in the order they were
      // tracked, so it isn't always the last event.
      var identity = eventsToSend.last { $0.identity?.appUserId != nil }?.identity
        ?? eventsToSend.last?.identity
      // Not every event has the user's entitlements, so they come from the
      // latest one that does.
      if identity?.activeEntitlementIds == nil {
        identity?.activeEntitlementIds = eventsToSend
          .last { $0.identity?.activeEntitlementIds != nil }?
          .identity?
          .activeEntitlementIds
      }
      for handler in handlers {
        handler?(.started)
      }
      let sentEvents = eventsToSend
      let discardCountWhenSent = discardCount
      Task { [network, weak self] in
        let delivery = await network.sendEvents(events: events, identity: identity)
        if delivery == .notSent || delivery == .failedForNow {
          await self?.requeue(
            sentEvents,
            isFailedUpload: delivery == .failedForNow,
            discardCountWhenSent: discardCountWhenSent
          )
        }
        for (index, handler) in handlers.enumerated() {
          handler?(.finished(delivery.result(at: index)))
        }
      }
    }

    if !elements.isEmpty && depth > 0 {
      return flushInternal(depth: depth - 1)
    }
  }
}
