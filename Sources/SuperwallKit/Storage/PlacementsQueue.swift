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
  }

  private let maxEventCount = 50
  private var elements: [QueuedEvent] = []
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
    configManager: ConfigManager
  ) {
    self.network = network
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
        isSentWhenTrackingIsOff: isSentWhenTrackingIsOff
      )
    )
    return true
  }

  /// The names of the events waiting to be flushed. For tests.
  var queuedEventNames: [String] {
    elements.compactMap { $0.data["event_name"].string }
  }

  /// Empties the queue, apart from the events that are sent whatever the
  /// tracking behavior.
  private func discardQueuedEvents() {
    let discarded = elements.filter { !$0.isSentWhenTrackingIsOff }
    elements.removeAll { !$0.isSentWhenTrackingIsOff }
    for event in discarded {
      event.onDelivery?(.finished(.failed))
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
      Task { [network] in
        let delivery = await network.sendEvents(events: events, identity: identity)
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
