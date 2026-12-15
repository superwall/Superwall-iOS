//
//  File.swift
//  
//
//  Created by Jake Mor on 8/16/21.
//

import Foundation
import Combine

extension Superwall {
  /// Tracks an analytical event by sending it to the server and, for internal Superwall placements, the delegate.
  ///
  /// - Parameters:
  ///   - event: The event you want to track.
	@discardableResult
  func track(_ event: Trackable) async -> TrackingResult {
    return await track(event, onDelivery: nil)
  }

  /// Tracks an event like ``track(_:)``.
  ///
  /// - Parameters:
  ///   - event: The event you want to track.
  ///   - onDelivery: Called with each step in sending the event to Superwall,
  ///     if it was queued for sending.
  @discardableResult
  func track(
    _ event: Trackable,
    onDelivery: PlacementsQueue.DeliveryHandler?
  ) async -> TrackingResult {
    // Get parameters to be sent to the delegate and stored in an event.
    let eventCreatedAt = (event as? PrivateSuperwallEvent)?.occurredAt ?? Date()
    let parameters = await TrackingLogic.processParameters(
      fromTrackableEvent: event,
      appSessionId: dependencyContainer.appSessionManager.appSession.id
    )

    // For a trackable superwall event, send params to delegate
    if let trackedEvent = event as? TrackableSuperwallEvent {
      let info = SuperwallEventInfo(
        event: trackedEvent.superwallEvent,
        params: parameters.delegateParams
      )

      await dependencyContainer.delegateAdapter.handleSuperwallEvent(withInfo: info)

      Logger.debug(
        logLevel: .debug,
        scope: .placements,
        message: "Logged Event",
        info: parameters.audienceFilterParams
      )
    }

    let eventData = PlacementData(
      name: event.rawName,
      parameters: JSON(parameters.audienceFilterParams),
      createdAt: eventCreatedAt
    )

    // If config doesn't exist yet we rely on previous saved feature flag
    // to determine whether to disable verbose placements.
    let existingDisableVerboseEvents = dependencyContainer.configManager.config?.featureFlags.disableVerbosePlacements
    let previousDisableVerboseEvents = dependencyContainer.storage.get(DisableVerbosePlacements.self)

    let verbosePlacements = existingDisableVerboseEvents ?? previousDisableVerboseEvents

    var isQueuedForSending = false
    if TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: verbosePlacements,
      isSandbox: dependencyContainer.makeIsSandbox()
    ) {
      isQueuedForSending = await dependencyContainer.placementsQueue.enqueue(
        data: eventData.jsonData,
        from: event,
        onDelivery: onDelivery
      )
    }
    saveOnDevice(eventData, from: event)

    // Only what actually goes to the server counts as sent. The queue learns of a
    // tracking-behavior change asynchronously, so check the options too.
    if isQueuedForSending,
      dependencyContainer.configManager.options.eventTrackingBehavior != .none,
      let deviceAttributes = event as? InternalSuperwallEvent.DeviceAttributes {
      dependencyContainer.deviceHelper.recordPublishedDeviceAttributes(
        deviceAttributes.deviceAttributes
      )
      // Catch a consent change that landed while these attributes were being built.
      reconcileAdConsentAfterPublish()
    }

    if event.canImplicitlyTriggerPaywall {
      Task.detached { [weak self] in
        await self?.handleImplicitTrigger(
          forPlacement: event,
          withData: eventData
        )
      }
		}

    return TrackingResult(
      data: eventData,
      parameters: parameters,
      isQueuedForSending: isQueuedForSending
    )
  }

  /// Stores the placement on-device, where audience filters count it.
  ///
  /// Private events only go to Superwall's servers, so what they carry isn't
  /// kept where audience filters can read it.
  private func saveOnDevice(
    _ eventData: PlacementData,
    from event: Trackable
  ) {
    guard !(event is PrivateSuperwallEvent) else {
      return
    }
    dependencyContainer.storage.coreDataManager.savePlacementData(eventData)
  }

  /// Attemps to implicitly trigger a paywall for a given analytical placement.
  ///
  ///  - Parameters:
  ///     - placement: The tracked placement.
  ///     - placementData: The placement data that could trigger a paywall.
  @MainActor
  func handleImplicitTrigger(
    forPlacement placement: Trackable,
    withData placementData: PlacementData
  ) async {
    #if canImport(WebKit)
    // Queue the work behind any register call already in flight and return,
    // so implicit triggers and `register` calls don't present over each other.
    registerTaskCoordinator.enqueue { [weak self] in
      await self?.internallyHandleImplicitTrigger(
        forPlacement: placement,
        withData: placementData
      )
    }
    #else
    // watchOS and tvOS can't show paywalls, so implicit triggers do nothing.
    #endif
  }

  #if canImport(WebKit)
  @MainActor
  private func internallyHandleImplicitTrigger(
    forPlacement placement: Trackable,
    withData placementData: PlacementData
  ) async {
    let presentationInfo: PresentationInfo = .implicitTrigger(placementData)

    var request = dependencyContainer.makePresentationRequest(
      presentationInfo,
      isPaywallPresented: isPaywallPresented,
      type: .presentation
    )

    do {
      try await waitForSubsStatusAndConfig(request, paywallStatePublisher: nil)
    } catch {
      return logErrors(from: request, error)
    }

    let triggeringOutcome = await TrackingLogic.canTriggerPaywall(
      placement,
      triggers: Set(dependencyContainer.configManager.triggersByPlacementName.keys),
      paywallViewController: paywallViewController
    )

    var statePublisher = PassthroughSubject<PaywallState, Never>()

    switch triggeringOutcome {
    case .deepLinkTrigger:
      await dismiss()
    case .closePaywallThenTriggerPaywall:
      guard let lastPresentationItems = presentationItems.last else {
        return
      }
      await dismissForNextPaywall()

      request.paywallOverrides = PaywallOverrides(featureGatingBehavior: lastPresentationItems.featureGatingBehavior)
      statePublisher = lastPresentationItems.statePublisher
    case .triggerPaywall:
      break
    case .dontTriggerPaywall:
      return
    }

    request.flags.isPaywallPresented = isPaywallPresented

    await internallyPresent(request, statePublisher)
  }
  #endif
}
