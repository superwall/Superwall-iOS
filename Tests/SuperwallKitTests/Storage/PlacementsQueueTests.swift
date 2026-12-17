//
//  PlacementsQueueTests.swift
//
//
//  Created by Yusuf Tör on 22/06/2026.
//
// swiftlint:disable all

import Testing
import Foundation
@testable import SuperwallKit

@Suite(.serialized)
struct PlacementsQueueTests {
  private let stubJSON = JSON(["event": "test"])

  // MARK: - EventTrackingBehavior.all

  @Test
  func all_allowsUserInitiatedTrack() async throws {
    let setup = makeQueue(behavior: .all)

    await setup.queue.enqueue(
      data: stubJSON,
      from: UserInitiatedPlacement.Track(
        rawName: "test",
        canImplicitlyTriggerPaywall: false,
        isFeatureGatable: false
      )
    )
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.count == 1)
  }

  @Test
  func all_allowsTriggerFire() async throws {
    let setup = makeQueue(behavior: .all)

    await setup.queue.enqueue(
      data: stubJSON,
      from: InternalSuperwallEvent.TriggerFire(
        triggerResult: .noAudienceMatch([]),
        triggerName: "test"
      )
    )
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.count == 1)
  }

  @Test
  func all_allowsUserAttributes() async throws {
    let setup = makeQueue(behavior: .all)

    await setup.queue.enqueue(
      data: stubJSON,
      from: InternalSuperwallEvent.UserAttributes(appInstalledAtString: "now")
    )
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.count == 1)
  }

  @Test
  func all_allowsInternalEvent() async throws {
    let setup = makeQueue(behavior: .all)

    await setup.queue.enqueue(data: stubJSON, from: InternalSuperwallEvent.AppOpen())
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.count == 1)
  }

  // MARK: - Identity

  @Test
  func flush_sendsEachUsersEventsInTheirOwnRequest() async throws {
    let setup = makeQueue(behavior: .all)
    let firstUser = EventIdentity(appUserId: "user_a", aliasId: "alias_a")
    let secondUser = EventIdentity(appUserId: nil, aliasId: "alias_b")

    for (name, identity) in [("a1", firstUser), ("a2", firstUser), ("b1", secondUser)] {
      await setup.queue.enqueue(
        data: JSON(["event_name": name]),
        from: InternalSuperwallEvent.AppOpen(),
        identity: identity
      )
    }
    await setup.queue.flushInternal()

    let requests = try await setup.network.sentEventRequests(atLeast: 2)
      .map { (names: $0.events.events.map { $0["event_name"].stringValue }, identity: $0.identity) }
      .sorted { $0.names.count > $1.names.count }
    #expect(requests.count == 2)
    #expect(requests.first?.names == ["a1", "a2"])
    #expect(requests.first?.identity == firstUser)
    #expect(requests.last?.names == ["b1"])
    #expect(requests.last?.identity == secondUser)
  }

  @Test
  func flush_sendsWithTheAppUserIdSetAfterAnEventWasQueued() async throws {
    let setup = makeQueue(behavior: .all)
    let anonymous = EventIdentity(appUserId: nil, aliasId: "alias_a")
    let identified = EventIdentity(appUserId: "user_a", aliasId: "alias_a")

    for identity in [anonymous, identified] {
      await setup.queue.enqueue(
        data: stubJSON,
        from: InternalSuperwallEvent.AppOpen(),
        identity: identity
      )
    }
    await setup.queue.flushInternal()

    let requests = try await setup.network.sentEventRequests(atLeast: 1)
    #expect(requests.count == 1)
    #expect(requests.first?.events.events.count == 2)
    #expect(requests.first?.identity == identified)
  }

  @Test
  func flush_keepsTheEntitlementsWhenAnEventWithoutThemIsQueuedLast() async throws {
    let setup = makeQueue(behavior: .all)
    let withEntitlements = EventIdentity(appUserId: "user_a", aliasId: "alias_a", activeEntitlementIds: "pro")
    // Named by the identity, which doesn't read the user's entitlements.
    let withoutEntitlements = EventIdentity(appUserId: "user_a", aliasId: "alias_a")

    for identity in [withEntitlements, withoutEntitlements] {
      await setup.queue.enqueue(
        data: stubJSON,
        from: InternalSuperwallEvent.AppOpen(),
        identity: identity
      )
    }
    await setup.queue.flushInternal()

    let requests = try await setup.network.sentEventRequests(atLeast: 1)
    #expect(requests.count == 1)
    #expect(requests.first?.events.events.count == 2)
    #expect(requests.first?.identity == withEntitlements)
  }

  @Test
  func completedIdentity_takesTheEntitlementsOfTheSameUser() {
    let named = EventIdentity(appUserId: nil, aliasId: "alias_a")
    let current = EventIdentity(appUserId: "user_a", aliasId: "alias_a", activeEntitlementIds: "pro")

    #expect(named.completed(from: current) == current)
  }

  @Test
  func completedIdentity_staysAsNamedOnceTheUserWasReplaced() {
    let named = EventIdentity(appUserId: "user_a", aliasId: "alias_a")
    let current = EventIdentity(appUserId: nil, aliasId: "alias_b", activeEntitlementIds: "pro")

    #expect(named.completed(from: current) == named)
  }

  @Test
  func completedIdentity_keepsTheEntitlementsItWasReadWith() {
    let named = EventIdentity(appUserId: "user_a", aliasId: "alias_a", activeEntitlementIds: "")
    let current = EventIdentity(appUserId: "user_a", aliasId: "alias_a", activeEntitlementIds: "pro")

    #expect(named.completed(from: current) == named)
  }

  @Test
  func flush_keepsTheAppUserIdWhenAnAnonymousEventIsQueuedLast() async throws {
    let setup = makeQueue(behavior: .all)
    let identified = EventIdentity(appUserId: "user_a", aliasId: "alias_a")
    // Tracked before `identify`, but it reached the queue after an event tracked after it.
    let anonymous = EventIdentity(appUserId: nil, aliasId: "alias_a")

    for identity in [identified, anonymous] {
      await setup.queue.enqueue(
        data: stubJSON,
        from: InternalSuperwallEvent.AppOpen(),
        identity: identity
      )
    }
    await setup.queue.flushInternal()

    let requests = try await setup.network.sentEventRequests(atLeast: 1)
    #expect(requests.count == 1)
    #expect(requests.first?.events.events.count == 2)
    #expect(requests.first?.identity == identified)
    // Sent after a reset, the request still names the identified user.
    let headers = try #require(requests.first?.identity?.applied(to: [
      "X-App-User-ID": "",
      "X-Alias-ID": "alias_b"
    ]))
    #expect(headers["X-App-User-ID"] == "user_a")
    #expect(headers["X-Alias-ID"] == "alias_a")
  }

  @Test
  func eventIdentity_readsBothAgainWhenTheUserIsReplacedMeanwhile() {
    let firstUser = EventIdentity(appUserId: "user_a", aliasId: "alias_a")
    let secondUser = EventIdentity(appUserId: nil, aliasId: "alias_b")
    var currentUser = firstUser
    var entitlementReads = 0

    let identity = EventIdentity.read(
      user: { currentUser },
      activeEntitlementIds: {
        entitlementReads += 1
        if entitlementReads == 1 {
          // The user is replaced while the first user's entitlements are read.
          currentUser = secondUser
          return "pro"
        }
        return ""
      }
    )

    #expect(entitlementReads == 2)
    #expect(identity.aliasId == "alias_b")
    #expect(identity.appUserId == nil)
    #expect(identity.activeEntitlementIds == "")
  }

  @Test
  func eventIdentity_readsOnceWhenTheUserStaysTheSame() {
    let user = EventIdentity(appUserId: "user_a", aliasId: "alias_a")
    var entitlementReads = 0

    let identity = EventIdentity.read(
      user: { user },
      activeEntitlementIds: {
        entitlementReads += 1
        return "pro"
      }
    )

    #expect(entitlementReads == 1)
    #expect(identity == EventIdentity(appUserId: "user_a", aliasId: "alias_a", activeEntitlementIds: "pro"))
  }

  @Test
  func eventIdentity_replacesHeadersThatNameAnotherUser() {
    let identity = EventIdentity(
      appUserId: nil,
      aliasId: "alias_a",
      activeEntitlementIds: "pro"
    )
    let headers = [
      "X-App-User-ID": "user_b",
      "X-Alias-ID": "alias_b",
      "X-Entitlements": "",
      "X-Platform": "iOS"
    ]

    let applied = identity.applied(to: headers)

    #expect(applied["X-App-User-ID"] == "")
    #expect(applied["X-Alias-ID"] == "alias_a")
    #expect(applied["X-Entitlements"] == "pro")
    #expect(applied["X-Platform"] == "iOS")
  }

  @Test
  func eventIdentity_keepsHeadersForTheSameUser() {
    // Tracked while anonymous, sent after the same user identified.
    let identity = EventIdentity(
      appUserId: nil,
      aliasId: "alias_a",
      activeEntitlementIds: ""
    )
    let headers = [
      "X-App-User-ID": "user_a",
      "X-Alias-ID": "alias_a",
      "X-Entitlements": "pro"
    ]

    #expect(identity.applied(to: headers) == headers)
  }

  // MARK: - Delivery

  private final class DeliveryRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _steps: [EventUploadStep] = []
    var steps: [EventUploadStep] { lock.withLock { _steps } }
    func record(_ step: EventUploadStep) { lock.withLock { _steps.append(step) } }

    /// The event's steps once its last one is in. The queue reports that from
    /// a task of its own, so this waits for it rather than for a fixed time.
    func finishedSteps() async throws -> [EventUploadStep] {
      let deadline = Date().addingTimeInterval(10)
      while Date() < deadline {
        let steps = self.steps
        if case .finished = steps.last {
          return steps
        }
        try await Task.sleep(nanoseconds: 1_000_000)
      }
      return steps
    }
  }

  @Test
  func delivery_reportsTheUploadResult() async throws {
    for succeeds in [true, false] {
      let setup = makeQueue(behavior: .all)
      setup.network.sendEventsResult = succeeds ? .delivered(rejectedIndexes: []) : .failed
      let recorder = DeliveryRecorder()

      await setup.queue.enqueue(
        data: stubJSON,
        from: InternalSuperwallEvent.AppOpen(),
        onDelivery: { recorder.record($0) }
      )
      await setup.queue.flushInternal()
      // It's reported as handed to the network before the upload ends.
      #expect(recorder.steps.first == .started)

      let steps = try await recorder.finishedSteps()
      #expect(steps == [.started, .finished(succeeds ? .delivered : .failed)])
    }
  }

  @Test
  func delivery_responsesThatDoNotSayWhatWasTakenCountAsFailed() throws {
    func delivery(_ json: String) throws -> EventsDelivery {
      try JSONDecoder.fromSnakeCase.decode(EventsResponse.self, from: Data(json.utf8)).delivery
    }

    #expect(try delivery(#"{"status": "ok"}"#) == .delivered(rejectedIndexes: []))
    #expect(
      try delivery(#"{"status": "partialSuccess", "invalid_indexes": [1]}"#) == .delivered(rejectedIndexes: [1])
    )
    // A partial success that doesn't say which events were turned down.
    #expect(try delivery(#"{"status": "partialSuccess"}"#) == .failed)
    // A status this version of the SDK doesn't know.
    #expect(try delivery(#"{"status": "accepted"}"#) == .failed)
    #expect(try delivery(#"{"status": "accepted", "invalid_indexes": []}"#) == .failed)
  }

  @Test
  func delivery_rejectedEventsReportRejection() async throws {
    let setup = makeQueue(behavior: .all)
    setup.network.sendEventsResult = .delivered(rejectedIndexes: [1])
    let first = DeliveryRecorder()
    let second = DeliveryRecorder()
    let third = DeliveryRecorder()

    // An event without a handler still takes up an index.
    await setup.queue.enqueue(data: stubJSON, from: InternalSuperwallEvent.AppOpen())
    for recorder in [first, second, third] {
      await setup.queue.enqueue(
        data: stubJSON,
        from: InternalSuperwallEvent.AppOpen(),
        onDelivery: { recorder.record($0) }
      )
    }
    await setup.queue.flushInternal()

    #expect(try await first.finishedSteps() == [.started, .finished(.rejected)])
    #expect(try await second.finishedSteps() == [.started, .finished(.delivered)])
    #expect(try await third.finishedSteps() == [.started, .finished(.delivered)])
  }

  @Test
  func delivery_discardedEventsReportFailure() async throws {
    let setup = makeQueue(behavior: .all)
    let recorder = DeliveryRecorder()

    await setup.queue.enqueue(
      data: stubJSON,
      from: InternalSuperwallEvent.AppOpen(),
      onDelivery: { recorder.record($0) }
    )
    await setup.queue.setTrackingBehavior(.superwallOnly)

    // Dropped without ever being handed to the network.
    #expect(recorder.steps == [.finished(.failed)])
    #expect(setup.network.sentEvents.isEmpty)
  }

  // MARK: - Sending again after a failed upload

  private func event(named name: String) -> JSON {
    JSON(["event_name": name])
  }

  /// The names of the queued events, once there are `count` of them. A failed
  /// upload puts its events back from a task of its own, so this waits for it
  /// rather than for a fixed time.
  private func queuedEventNames(
    in queue: PlacementsQueue,
    count: Int
  ) async throws -> [String] {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      let names = await queue.queuedEventNames
      if names.count == count {
        return names
      }
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    return await queue.queuedEventNames
  }

  @Test
  func failedForNow_sendsTheEventsAgainWithTheNextFlush() async throws {
    let setup = makeQueue(behavior: .all)
    setup.network.sendEventsResult = .failedForNow

    for name in ["a1", "a2"] {
      await setup.queue.enqueue(data: event(named: name), from: InternalSuperwallEvent.AppOpen())
    }
    await setup.queue.flushInternal()
    #expect(try await queuedEventNames(in: setup.queue, count: 2) == ["a1", "a2"])

    setup.network.sendEventsResult = .delivered(rejectedIndexes: [])
    await setup.queue.flushInternal()

    let requests = try await setup.network.sentEventRequests(atLeast: 2)
    #expect(requests.count == 2)
    #expect(requests.last?.events.events.map { $0["event_name"].stringValue } == ["a1", "a2"])
    #expect(await setup.queue.queuedEventNames.isEmpty)
  }

  @Test
  func failed_doesNotSendTheEventsAgain() async throws {
    let setup = makeQueue(behavior: .all)
    setup.network.sendEventsResult = .failed
    let recorder = DeliveryRecorder()

    await setup.queue.enqueue(data: event(named: "a1"), from: InternalSuperwallEvent.AppOpen())
    await setup.queue.enqueue(
      data: event(named: "a2"),
      from: InternalSuperwallEvent.AppOpen(),
      onDelivery: { recorder.record($0) }
    )
    await setup.queue.flushInternal()

    // The last step is reported once the queue has dealt with the failure.
    #expect(try await recorder.finishedSteps() == [.started, .finished(.failed)])
    #expect(await setup.queue.queuedEventNames.isEmpty)
  }

  @Test
  func failedForNow_leavesAnEventWithADeliveryHandlerToWhoeverTrackedIt() async throws {
    let setup = makeQueue(behavior: .all)
    setup.network.sendEventsResult = .failedForNow
    let recorder = DeliveryRecorder()

    await setup.queue.enqueue(data: event(named: "a1"), from: InternalSuperwallEvent.AppOpen())
    await setup.queue.enqueue(
      data: event(named: "a2"),
      from: InternalSuperwallEvent.AppOpen(),
      onDelivery: { recorder.record($0) }
    )
    await setup.queue.flushInternal()

    #expect(try await recorder.finishedSteps() == [.started, .finished(.failed)])
    #expect(await setup.queue.queuedEventNames == ["a1"])
  }

  @Test
  func failedForNow_keepsTheOrderWithEventsQueuedDuringTheUpload() async throws {
    let setup = makeQueue(behavior: .all)
    setup.network.sendEventsResult = .failedForNow
    let (hold, release) = AsyncStream<Void>.makeStream()
    setup.network.holdSendEvents = {
      for await _ in hold {
        break
      }
    }

    for name in ["a1", "a2"] {
      await setup.queue.enqueue(data: event(named: name), from: InternalSuperwallEvent.AppOpen())
    }
    await setup.queue.flushInternal()
    _ = try await setup.network.sentEventRequests(atLeast: 1)
    await setup.queue.enqueue(data: event(named: "a3"), from: InternalSuperwallEvent.AppOpen())
    release.yield()

    #expect(try await queuedEventNames(in: setup.queue, count: 3) == ["a1", "a2", "a3"])
  }

  @Test(arguments: [EventTrackingBehavior.superwallOnly, .none])
  func failedForNow_dropsTheEventsWhenTrackingWasTurnedDownDuringTheUpload(
    behavior: EventTrackingBehavior
  ) async throws {
    let setup = makeQueue(behavior: .all)
    setup.network.sendEventsResult = .failedForNow
    let (hold, release) = AsyncStream<Void>.makeStream()
    setup.network.holdSendEvents = {
      for await _ in hold {
        break
      }
    }
    let recorder = DeliveryRecorder()

    await setup.queue.enqueue(data: event(named: "a1"), from: InternalSuperwallEvent.AppOpen())
    await setup.queue.enqueue(
      data: event(named: "a2"),
      from: InternalSuperwallEvent.AppOpen(),
      onDelivery: { recorder.record($0) }
    )
    await setup.queue.flushInternal()
    _ = try await setup.network.sentEventRequests(atLeast: 1)
    await setup.queue.setTrackingBehavior(behavior)
    release.yield()

    #expect(try await recorder.finishedSteps() == [.started, .finished(.failed)])
    #expect(await setup.queue.queuedEventNames.isEmpty)
  }

  @Test
  func failedForNow_dropsTheOldestEventsBeyondTheLimit() async throws {
    let setup = makeQueue(behavior: .all, maxQueuedEventCount: 3)
    setup.network.sendEventsResult = .failedForNow

    for name in ["a1", "a2", "a3", "a4", "a5"] {
      await setup.queue.enqueue(data: event(named: name), from: InternalSuperwallEvent.AppOpen())
    }
    await setup.queue.flushInternal()

    #expect(try await queuedEventNames(in: setup.queue, count: 3) == ["a3", "a4", "a5"])
  }

  /// Flushes `count` times with one event, waiting for each upload to fail,
  /// and returns the events left in the queue.
  private func queuedEventNames(
    afterFailedUploads count: Int,
    endingAs delivery: EventsDelivery
  ) async throws -> [String] {
    let setup = makeQueue(behavior: .all)
    setup.network.sendEventsResult = delivery
    await setup.queue.enqueue(data: event(named: "a1"), from: InternalSuperwallEvent.AppOpen())

    for _ in 0..<count {
      // Not put back itself, so its last step says the queue has dealt with
      // the failure.
      let recorder = DeliveryRecorder()
      await setup.queue.enqueue(
        data: event(named: "marker"),
        from: InternalSuperwallEvent.AppOpen(),
        onDelivery: { recorder.record($0) }
      )
      await setup.queue.flushInternal()
      _ = try await recorder.finishedSteps()
    }
    return await setup.queue.queuedEventNames
  }

  @Test
  func failedForNow_dropsAnEventOnceItsUploadHasFailedThreeTimes() async throws {
    #expect(try await queuedEventNames(afterFailedUploads: 2, endingAs: .failedForNow) == ["a1"])
    #expect(try await queuedEventNames(afterFailedUploads: 3, endingAs: .failedForNow).isEmpty)
  }

  @Test
  func notSent_keepsTheEventHoweverOftenTheUploadFails() async throws {
    #expect(try await queuedEventNames(afterFailedUploads: 5, endingAs: .notSent) == ["a1"])
  }

  @Test
  func failure_saysWhetherSendingAgainMayWork() {
    // The request never left the device or found the collector.
    #expect(EventsDelivery.failure(from: URLError(.notConnectedToInternet)) == .notSent)
    #expect(EventsDelivery.failure(from: URLError(.cannotFindHost)) == .notSent)
    // The request may have reached the collector.
    #expect(EventsDelivery.failure(from: URLError(.timedOut)) == .failedForNow)
    #expect(EventsDelivery.failure(from: URLError(.networkConnectionLost)) == .failedForNow)
    // Waiting doesn't change the answer.
    #expect(EventsDelivery.failure(from: URLError(.unsupportedURL)) == .failed)
    #expect(EventsDelivery.failure(from: URLError(.appTransportSecurityRequiresSecureConnection)) == .failed)
    // The collector couldn't take the request for now.
    #expect(EventsDelivery.failure(from: NetworkError.http(statusCode: 503)) == .failedForNow)
    #expect(EventsDelivery.failure(from: NetworkError.http(statusCode: 429)) == .failedForNow)
    // The collector turned the request down.
    #expect(EventsDelivery.failure(from: NetworkError.http(statusCode: 400)) == .failed)
    #expect(EventsDelivery.failure(from: NetworkError.notAuthenticated) == .failed)
    #expect(EventsDelivery.failure(from: NetworkError.notFound) == .failed)
    // The collector answered, so it may have the events.
    #expect(EventsDelivery.failure(from: NetworkError.decoding) == .failed)
    #expect(EventsDelivery.failure(from: NetworkError.trackingDisabled) == .failed)
  }

  // MARK: - Events sent with tracking off

  /// An opt-out token event. `isOwed` is whether Superwall already has the
  /// token opted in, which is what lets it go with tracking off.
  private func optOutEvent(isOwed: Bool) -> PrivateSuperwallEvent.NotificationToken {
    PrivateSuperwallEvent.NotificationToken(
      payload: NotificationTokenPayload(
        address: "deadbeef",
        apnsEnvironment: .production,
        apnsTopic: "com.example.app",
        authorizationOptions: 7,
        permissionStatus: .authorized,
        enabled: false,
        appVersion: "2.3.4",
        sdkVersion: "4.19.2"
      ),
      isSentWhenTrackingIsOff: isOwed
    )
  }

  @Test
  func none_stillSendsANotificationOptOut() async throws {
    let setup = makeQueue(behavior: .none)

    let recorder = DeliveryRecorder()
    let unknownToken = await setup.queue.enqueue(data: stubJSON, from: optOutEvent(isOwed: false))
    let optOut = await setup.queue.enqueue(
      data: stubJSON,
      from: optOutEvent(isOwed: true),
      onDelivery: { recorder.record($0) }
    )
    await setup.queue.flushInternal()

    #expect(try await recorder.finishedSteps() == [.started, .finished(.delivered)])
    #expect(unknownToken == false)
    #expect(optOut == true)
    #expect(setup.network.sentEvents.count == 1)
    #expect(setup.network.sentEvents.first?.events.count == 1)
  }

  @Test
  func none_setTrackingBehaviorKeepsAQueuedNotificationOptOut() async throws {
    let setup = makeQueue(behavior: .all)
    let dropped = DeliveryRecorder()
    let unknownToken = DeliveryRecorder()
    let kept = DeliveryRecorder()

    await setup.queue.enqueue(
      data: stubJSON,
      from: InternalSuperwallEvent.AppOpen(),
      onDelivery: { dropped.record($0) }
    )
    // An opt-out carrying a token Superwall hasn't had is dropped too.
    await setup.queue.enqueue(
      data: stubJSON,
      from: optOutEvent(isOwed: false),
      onDelivery: { unknownToken.record($0) }
    )
    await setup.queue.enqueue(
      data: stubJSON,
      from: optOutEvent(isOwed: true),
      onDelivery: { kept.record($0) }
    )
    await setup.queue.setTrackingBehavior(.none)
    #expect(dropped.steps == [.finished(.failed)])
    #expect(unknownToken.steps == [.finished(.failed)])
    #expect(kept.steps.isEmpty)

    await setup.queue.flushInternal()

    #expect(try await kept.finishedSteps() == [.started, .finished(.delivered)])
    #expect(setup.network.sentEvents.count == 1)
    #expect(setup.network.sentEvents.first?.events.count == 1)
  }

  // MARK: - EventTrackingBehavior.superwallOnly

  @Test
  func superwallOnly_blocksUserInitiatedTrack() async throws {
    let setup = makeQueue(behavior: .superwallOnly)

    await setup.queue.enqueue(
      data: stubJSON,
      from: UserInitiatedPlacement.Track(
        rawName: "test",
        canImplicitlyTriggerPaywall: false,
        isFeatureGatable: false
      )
    )
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.isEmpty)
  }

  @Test
  func superwallOnly_blocksTriggerFire() async throws {
    let setup = makeQueue(behavior: .superwallOnly)

    await setup.queue.enqueue(
      data: stubJSON,
      from: InternalSuperwallEvent.TriggerFire(
        triggerResult: .noAudienceMatch([]),
        triggerName: "test"
      )
    )
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.isEmpty)
  }

  @Test
  func superwallOnly_blocksUserAttributes() async throws {
    let setup = makeQueue(behavior: .superwallOnly)

    await setup.queue.enqueue(
      data: stubJSON,
      from: InternalSuperwallEvent.UserAttributes(appInstalledAtString: "now")
    )
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.isEmpty)
  }

  @Test
  func superwallOnly_allowsInternalEvent() async throws {
    let setup = makeQueue(behavior: .superwallOnly)

    await setup.queue.enqueue(data: stubJSON, from: InternalSuperwallEvent.AppOpen())
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.count == 1)
  }

  @Test
  func superwallOnly_allowsConfigAttributes() async throws {
    // ConfigAttributes is a Superwall-internal event, so it is permitted under
    // .superwallOnly — which is why the `eventTrackingBehavior` setter still
    // tracks it for .superwallOnly and only skips it for .none.
    let setup = makeQueue(behavior: .superwallOnly)

    await setup.queue.enqueue(
      data: stubJSON,
      from: InternalSuperwallEvent.ConfigAttributes(
        options: SuperwallOptions(),
        hasExternalPurchaseController: false,
        hasDelegate: false
      )
    )
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.count == 1)
  }

  // MARK: - EventTrackingBehavior.none

  @Test
  func none_blocksAllEvents() async throws {
    let setup = makeQueue(behavior: .none)

    await setup.queue.enqueue(data: stubJSON, from: InternalSuperwallEvent.AppOpen())
    await setup.queue.enqueue(
      data: stubJSON,
      from: InternalSuperwallEvent.UserAttributes(appInstalledAtString: "now")
    )
    await setup.queue.enqueue(
      data: stubJSON,
      from: UserInitiatedPlacement.Track(
        rawName: "test",
        canImplicitlyTriggerPaywall: false,
        isFeatureGatable: false
      )
    )
    await setup.queue.enqueue(
      data: stubJSON,
      from: InternalSuperwallEvent.TriggerFire(
        triggerResult: .noAudienceMatch([]),
        triggerName: "test"
      )
    )
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.isEmpty)
  }

  @Test
  func none_blocksConfigAttributes() async throws {
    // Backs up the `eventTrackingBehavior` setter's early return for .none: even
    // if a config-attributes event reached the queue (losing the Task-ordering
    // race), the queue still blocks it once the behavior is .none.
    let setup = makeQueue(behavior: .none)

    await setup.queue.enqueue(
      data: stubJSON,
      from: InternalSuperwallEvent.ConfigAttributes(
        options: SuperwallOptions(),
        hasExternalPurchaseController: false,
        hasDelegate: false
      )
    )
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.isEmpty)
  }

  @Test
  func superwallOnly_setTrackingBehaviorDiscardsBuffer() async throws {
    let setup = makeQueue(behavior: .all)
    await setup.queue.enqueue(data: stubJSON, from: InternalSuperwallEvent.AppOpen())
    await setup.queue.enqueue(data: stubJSON, from: InternalSuperwallEvent.AppOpen())

    await setup.queue.setTrackingBehavior(.superwallOnly)
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.isEmpty)
  }

  @Test
  func none_setTrackingBehaviorDiscardsBufferAndBlocksFlush() async throws {
    // Covers both the eager clear and the flush-time guard in one shot.
    let setup = makeQueue(behavior: .all)
    await setup.queue.enqueue(data: stubJSON, from: InternalSuperwallEvent.AppOpen())
    await setup.queue.enqueue(data: stubJSON, from: InternalSuperwallEvent.AppOpen())

    // Simulate the runtime opt-out (mirrors what Superwall.shared setter does).
    await setup.queue.setTrackingBehavior(.none)
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(setup.network.sentEvents.isEmpty)
  }

  // MARK: - Events sent in a request of their own

  @Test
  func ownRequestEvent_isSentWithoutTheQueuedEvents() async throws {
    let setup = makeQueue(behavior: .all)

    await setup.queue.enqueue(data: JSON(["event_name": "app_open"]), from: InternalSuperwallEvent.AppOpen())
    let wasAllowed = await setup.queue.enqueue(
      data: JSON(["event_name": "sdk_environment"]),
      from: PrivateSuperwallEvent.SDKEnvironment(info: .stub())
    )
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(wasAllowed)
    #expect(setup.network.sentEvents.map { $0.events.map { $0["event_name"].string } } == [["sdk_environment"]])
    #expect(await setup.queue.queuedEventNames == ["app_open"])

    // Nothing is left queued for a flush after the test's network has gone.
    await setup.queue.flushInternal()
    try await Task.sleep(nanoseconds: 100_000_000)
    #expect(setup.network.sentEvents.count == 2)
  }

  @Test
  func ownRequestEvent_whenTrackingIsOff_isNotSent() async throws {
    let setup = makeQueue(behavior: .none)

    let wasAllowed = await setup.queue.enqueue(
      data: JSON(["event_name": "sdk_environment"]),
      from: PrivateSuperwallEvent.SDKEnvironment(info: .stub())
    )
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(!wasAllowed)
    #expect(setup.network.sentEvents.isEmpty)
  }

  // MARK: - Deprecated isExternalDataCollectionEnabled backwards compatibility

  @Test
  func deprecatedFalse_mapsToSuperwallOnly() {
    let options = SuperwallOptions()
    options.isExternalDataCollectionEnabled = false
    #expect(options.eventTrackingBehavior == .superwallOnly)
  }

  @Test
  func deprecatedTrue_mapsToAll() {
    let options = SuperwallOptions()
    options.eventTrackingBehavior = .superwallOnly
    options.isExternalDataCollectionEnabled = true
    #expect(options.eventTrackingBehavior == .all)
  }

  @Test
  func deprecatedFalse_preservesNone() {
    let options = SuperwallOptions()
    options.eventTrackingBehavior = .none
    options.isExternalDataCollectionEnabled = false
    #expect(options.eventTrackingBehavior == .none)
  }

  @Test
  func deprecatedGetter_trueWhenAll() {
    let options = SuperwallOptions()
    options.eventTrackingBehavior = .all
    #expect(options.isExternalDataCollectionEnabled == true)
  }

  @Test
  func deprecatedGetter_falseWhenSuperwallOnly() {
    let options = SuperwallOptions()
    options.eventTrackingBehavior = .superwallOnly
    #expect(options.isExternalDataCollectionEnabled == false)
  }

  @Test
  func deprecatedGetter_falseWhenNone() {
    let options = SuperwallOptions()
    options.eventTrackingBehavior = .none
    #expect(options.isExternalDataCollectionEnabled == false)
  }

  // MARK: - Helpers

  private struct QueueSetup {
    let queue: PlacementsQueue
    let network: NetworkMock
    // Keep network and its dependencyContainer alive; network is the only unowned ref the queue holds.
    let configManager: ConfigManager
    let dependencyContainer: DependencyContainer
  }

  private func makeQueue(
    behavior: EventTrackingBehavior,
    maxQueuedEventCount: Int = 500
  ) -> QueueSetup {
    let options = SuperwallOptions()
    options.eventTrackingBehavior = behavior

    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(options: options, factory: dependencyContainer)
    let configManager = ConfigManager(
      options: options,
      storeKitManager: dependencyContainer.storeKitManager,
      storage: dependencyContainer.storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: dependencyContainer.deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )
    let queue = PlacementsQueue(
      network: network,
      configManager: configManager,
      maxQueuedEventCount: maxQueuedEventCount
    )
    return QueueSetup(
      queue: queue,
      network: network,
      configManager: configManager,
      dependencyContainer: dependencyContainer
    )
  }
}
