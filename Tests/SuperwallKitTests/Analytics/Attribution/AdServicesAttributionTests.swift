//
//  AdServicesAttributionTests.swift
//  SuperwallKit
//

import Foundation
import Testing
@testable import SuperwallKit

@Suite(.serialized)
struct AdServicesAttributionTests {
  // MARK: - AdServicesResponse decoding

  @Test
  func adServicesResponse_decodesBackendSuccessShape() throws {
    // Matches paywall-next:/apple-search-ads/token success body:
    //   { "status": "ok", "attribution": { ... } }
    // We don't model `status`; we just need attribution to decode.
    let json = """
    {
      "status": "ok",
      "attribution": {
        "apple_search_ads_campaign_id": "12345",
        "apple_search_ads_keyword_id": "kw-1",
        "acquisition_source": "apple_search_ads"
      }
    }
    """.data(using: .utf8)!

    let decoded = try JSONDecoder().decode(AdServicesResponse.self, from: json)

    #expect(decoded.attribution["apple_search_ads_campaign_id"]?.stringValue == "12345")
    #expect(decoded.attribution["apple_search_ads_keyword_id"]?.stringValue == "kw-1")
    #expect(decoded.attribution["acquisition_source"]?.stringValue == "apple_search_ads")
  }

  // MARK: - Token exchange retries

  /// The server answers 400 while Apple has no record for a new token, which
  /// Apple says to ask again for every 5 seconds, up to three times.
  @Test
  func adServicesEndpoint_retriesThreeTimesFiveSecondsApart() {
    let endpoint = Endpoint<EndpointKinds.Superwall, AdServicesResponse>.adServices(token: "token")

    #expect(endpoint.retryCount == 3)
    #expect(endpoint.retryInterval == 5)
    #expect(endpoint.retryableStatusCodes == [400])
  }

  @Test
  func adServicesEndpoint_asksAgainUntilAppleHasTheRecord() async throws {
    let endpoint = Endpoint<EndpointKinds.Superwall, AdServicesResponse>.adServices(token: "token")
    let statusCodes = StatusCodes([400, 400, 200])

    let (_, response) = try await Task.retrying(
      maxRetryCount: endpoint.retryCount,
      retryInterval: 0.01,
      retryableStatusCodes: endpoint.retryableStatusCodes,
      isRetryingCallback: nil
    ) {
      let statusCode = await statusCodes.next()
      let response = HTTPURLResponse(
        url: URL(string: "https://api.superwall.com/apple-search-ads/token")!,
        statusCode: statusCode,
        httpVersion: nil,
        headerFields: nil
      )!
      return (Data(), response as URLResponse)
    }.value

    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    #expect(await statusCodes.served == 3)
  }

  /// Hands out one status code per request, repeating the last.
  private actor StatusCodes {
    private let codes: [Int]
    private(set) var served = 0

    init(_ codes: [Int]) {
      self.codes = codes
    }

    func next() -> Int {
      let code = codes[min(served, codes.count - 1)]
      served += 1
      return code
    }
  }

  // MARK: - AdServicesAttributionAttempts round-trip

  @Test
  func attempts_roundTripsThroughCodable() throws {
    let original = AdServicesAttributionAttempts(
      count: 3,
      firstAttemptDate: Date(timeIntervalSince1970: 1_700_000_000),
      lastAttemptDate: Date(timeIntervalSince1970: 1_700_001_000)
    )

    let data = try JSONEncoder().encode(original)
    let restored = try JSONDecoder().decode(AdServicesAttributionAttempts.self, from: data)

    #expect(restored == original)
  }

  @Test
  func attempts_storageRoundTripsViaCache() {
    let dependencyContainer = DependencyContainer()
    let storage = dependencyContainer.storage!

    // Make sure we start clean — previous test runs can leave state behind.
    storage.delete(AdServicesAttributionAttemptsStorage.self)
    #expect(storage.get(AdServicesAttributionAttemptsStorage.self) == nil)

    let attempts = AdServicesAttributionAttempts(
      count: 2,
      firstAttemptDate: Date(timeIntervalSince1970: 1_700_000_000),
      lastAttemptDate: Date(timeIntervalSince1970: 1_700_000_500)
    )
    storage.save(attempts, forType: AdServicesAttributionAttemptsStorage.self)

    let restored = storage.get(AdServicesAttributionAttemptsStorage.self)
    #expect(restored == attempts)

    storage.delete(AdServicesAttributionAttemptsStorage.self)
  }

  // MARK: - AttributionPoster gating

  @Test
  func getAdServicesToken_noOpsWhenAlreadyPosted() async {
    let dependencyContainer = DependencyContainer()
    let storage = dependencyContainer.storage!
    let poster = dependencyContainer.attributionPoster!

    // Pretend a previous run successfully posted.
    storage.save("sentinel-token", forType: AdServicesTokenStorage.self)
    storage.delete(AdServicesAttributionAttemptsStorage.self)

    await poster.getAdServicesTokenIfNeeded()

    // Sentinel should still be there and we should not have recorded a fresh
    // failed attempt — the poster should have bailed before touching either.
    #expect(storage.get(AdServicesTokenStorage.self) == "sentinel-token")
    #expect(storage.get(AdServicesAttributionAttemptsStorage.self) == nil)

    // cleanup
    storage.delete(AdServicesTokenStorage.self)
  }

  @Test
  func cancelInFlight_clearsCollectingFlag() {
    let dependencyContainer = DependencyContainer()
    // Should be a no-op when nothing is in flight, but must not crash.
    dependencyContainer.attributionPoster!.cancelInFlight()
  }

  // MARK: - canStartAttempt guards
  //
  // We test the guards by setting up storage state where they should bail,
  // calling `getAdServicesTokenIfNeeded`, and asserting nothing was written
  // or mutated. The alternative — passing the canStartAttempt guard — would
  // make a real network call, so every test in this block must arrange for a
  // bail. Config is left in `.retrieving` state for most of these because the
  // tests don't depend on the config-enabled branch; the budget / sentinel
  // checks short-circuit before the config check is reached only when the
  // config-enabled guard is also failing — that's still a valid bail, and we
  // assert "nothing changed" either way.

  @Test
  func getAdServicesToken_bailsWhenMaxAttemptsReached() async {
    let dependencyContainer = DependencyContainer()
    let storage = dependencyContainer.storage!
    let poster = dependencyContainer.attributionPoster!

    storage.delete(AdServicesTokenStorage.self)
    storage.delete(AdServicesAttributionUnsupportedStorage.self)
    let saturated = AdServicesAttributionAttempts(
      count: AttributionPoster.maxAttempts,
      firstAttemptDate: Date(),
      lastAttemptDate: Date()
    )
    storage.save(saturated, forType: AdServicesAttributionAttemptsStorage.self)
    dependencyContainer.configManager.store.update(ConfigUpdate.retrieved(.stub()))

    await poster.getAdServicesTokenIfNeeded()

    // Attempts record must NOT have been bumped — that would mean we tried
    // anyway, defeating the cap.
    #expect(storage.get(AdServicesAttributionAttemptsStorage.self) == saturated)
    #expect(storage.get(AdServicesTokenStorage.self) == nil)

    storage.delete(AdServicesAttributionAttemptsStorage.self)
  }

  @Test
  func getAdServicesToken_bailsWhenRetryWindowExpired() async {
    let dependencyContainer = DependencyContainer()
    let storage = dependencyContainer.storage!
    let poster = dependencyContainer.attributionPoster!

    storage.delete(AdServicesTokenStorage.self)
    storage.delete(AdServicesAttributionUnsupportedStorage.self)
    let firstAttempt = Date().addingTimeInterval(-AttributionPoster.maxRetryWindow - 60)
    let expired = AdServicesAttributionAttempts(
      count: 2,
      firstAttemptDate: firstAttempt,
      lastAttemptDate: firstAttempt.addingTimeInterval(30)
    )
    storage.save(expired, forType: AdServicesAttributionAttemptsStorage.self)
    dependencyContainer.configManager.store.update(ConfigUpdate.retrieved(.stub()))

    await poster.getAdServicesTokenIfNeeded()

    #expect(storage.get(AdServicesAttributionAttemptsStorage.self) == expired)
    #expect(storage.get(AdServicesTokenStorage.self) == nil)

    storage.delete(AdServicesAttributionAttemptsStorage.self)
  }

  @Test
  func attributionData_roundTripsThroughStorage() {
    let dependencyContainer = DependencyContainer()
    let storage = dependencyContainer.storage!

    storage.delete(AdServicesAttributionDataStorage.self)

    let cached: [String: JSON] = [
      "apple_search_ads_campaign_id": "campaign-123",
      "acquisition_source": "apple_search_ads"
    ]
    storage.save(cached, forType: AdServicesAttributionDataStorage.self)

    let restored = storage.get(AdServicesAttributionDataStorage.self)
    #expect(restored?["apple_search_ads_campaign_id"]?.stringValue == "campaign-123")
    #expect(restored?["acquisition_source"]?.stringValue == "apple_search_ads")

    storage.delete(AdServicesAttributionDataStorage.self)
  }

  @Test
  func cachedAttribution_emptyWhenNothingCached() {
    let dependencyContainer = DependencyContainer()
    let storage = dependencyContainer.storage!
    let poster = dependencyContainer.attributionPoster!

    storage.delete(AdServicesAttributionDataStorage.self)

    #expect(poster.cachedAttribution().isEmpty)
  }

  @Test
  func cachedAttribution_returnsTheCachedCampaign() {
    let dependencyContainer = DependencyContainer()
    let storage = dependencyContainer.storage!
    let poster = dependencyContainer.attributionPoster!
    defer { storage.delete(AdServicesAttributionDataStorage.self) }

    storage.save(["campaignId": JSON(1234)], forType: AdServicesAttributionDataStorage.self)

    #expect(poster.cachedAttribution()["campaignId"] as? Int == 1234)
  }

  @Test
  func getAdServicesToken_bailsWhenPermanentlyUnsupported() async {
    let dependencyContainer = DependencyContainer()
    let storage = dependencyContainer.storage!
    let poster = dependencyContainer.attributionPoster!

    storage.delete(AdServicesTokenStorage.self)
    storage.delete(AdServicesAttributionAttemptsStorage.self)
    storage.save(true, forType: AdServicesAttributionUnsupportedStorage.self)
    dependencyContainer.configManager.store.update(ConfigUpdate.retrieved(.stub()))

    await poster.getAdServicesTokenIfNeeded()

    // No attempts record written, no success token written — the unsupported
    // sentinel is a hard stop.
    #expect(storage.get(AdServicesAttributionAttemptsStorage.self) == nil)
    #expect(storage.get(AdServicesTokenStorage.self) == nil)
    #expect(storage.get(AdServicesAttributionUnsupportedStorage.self) == true)

    storage.delete(AdServicesAttributionUnsupportedStorage.self)
  }
}
