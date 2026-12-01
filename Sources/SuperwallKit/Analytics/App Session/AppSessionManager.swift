//
//  File.swift
//  
//
//  Created by Yusuf Tör on 04/05/2022.
//

import Foundation
import Combine

class AppSessionManager {
  var appSessionTimeout: Milliseconds?

  private(set) var appSession = AppSession()
  private var lastAppClose: Date?
  private var didTrackAppLaunch = false
  private var cancellable: AnyCancellable?

  private unowned let configManager: ConfigManager
  private unowned let storage: Storage
  private unowned let delegate: DeviceHelperFactory & UserAttributesPlacementFactory
  /// Catches ATT changes made while the app was in the background, e.g. in Settings.
  private let republishIfAdConsentChanged: () async -> Void
  /// Starts sending the SDKs the app includes if they've changed, without waiting
  /// for it. Tests pass their own.
  private let trackSDKEnvironment: () -> Void
  /// Where app lifecycle notifications are observed. Tests pass their own.
  private let notificationCenter: NotificationCenter

  init(
    configManager: ConfigManager,
    identityManager: IdentityManager,
    storage: Storage,
    delegate: DeviceHelperFactory & UserAttributesPlacementFactory,
    republishIfAdConsentChanged: @escaping () async -> Void = {
      await Superwall.shared.republishDeviceAttributesIfAdConsentChanged()
    },
    notificationCenter: NotificationCenter = .default,
    trackSDKEnvironment: @escaping () -> Void = {
      // Reading the app's classes takes a while, and the rest of the launch,
      // such as `first_seen`, shouldn't wait for it.
      Task(priority: .utility) {
        await SDKEnvironmentReportOnce.shared.run {
          SDKEnvironmentReporter.live(superwall: Superwall.shared)
        }
      }
    }
  ) {
    self.republishIfAdConsentChanged = republishIfAdConsentChanged
    self.trackSDKEnvironment = trackSDKEnvironment
    self.notificationCenter = notificationCenter
    self.configManager = configManager
    self.storage = storage
    self.delegate = delegate
    Task {
      await addActiveStateObservers()
    }
    listenForAppSessionTimeout()
  }

  // MARK: - Listeners
  @MainActor
  private func addActiveStateObservers() {
    notificationCenter.addObserver(
      self,
      selector: #selector(applicationWillResignActive),
      name: SystemInfo.applicationWillResignActiveNotification,
      object: nil
    )
    notificationCenter.addObserver(
      self,
      selector: #selector(applicationDidBecomeActive),
      name: SystemInfo.applicationDidBecomeActiveNotification,
      object: nil
    )
    // A nil name would observe every notification, so skip it where the
    // platform has no terminate notification.
    if let willTerminate = SystemInfo.applicationWillTerminateNotification {
      notificationCenter.addObserver(
        self,
        selector: #selector(applicationWillTerminate),
        name: willTerminate,
        object: nil
      )
    }
  }

  func listenForAppSessionTimeout() {
    cancellable = configManager.configState
      .compactMap { $0.getConfig() }
      .sink(
        receiveCompletion: { _ in },
        receiveValue: { [weak self] config in
          guard let self = self else {
            return
          }
          self.appSessionTimeout = config.appSessionTimeout

          // Account for the fact that dev may have delayed the init of Superwall
          // such that applicationDidBecomeActive() doesn't activate.
          if !self.didTrackAppLaunch {
            Task {
              await self.sessionCouldRefresh()
            }
          }
        }
      )
  }

  @objc private func applicationWillResignActive() {
    storage.recordFirstSessionTracked()
    Task {
      await Superwall.shared.track(InternalSuperwallEvent.AppClose())
    }
    lastAppClose = Date()
    appSession.endAt = Date()
  }

  @objc private func applicationWillTerminate() {
    appSession.endAt = Date()
  }

  @objc private func applicationDidBecomeActive() {
    Task {
      await didBecomeActive()
    }
  }

  /// Handles the app becoming active. Internal so tests can await it rather than post
  /// the app-wide notification, which every live manager would react to.
  func didBecomeActive() async {
    // A config that failed to load is fetched again each time the app becomes
    // active, as on Android.
    configManager.fetchConfigurationIfFailed()
    await Superwall.shared.track(InternalSuperwallEvent.AppOpen())
    await sessionCouldRefresh()
    // After the session check, which may already have sent fresh device attributes.
    await republishIfAdConsentChanged()
  }

  // MARK: - Logic

  /// Tries to track a new app session, then app launch, then first seen.
  ///
  /// Note: Order is important here because we need to check if it's an app launch
  /// when deciding whether to track device attributes/session start.
  private func sessionCouldRefresh() async {
    await detectNewSession()
    await trackAppLaunch()
    storage.recordFirstSeenTracked()
  }

  private func detectNewSession() async {
    let didStartNewSession = AppSessionLogic.didStartNewSession(
      lastAppClose,
      withSessionTimeout: appSessionTimeout
    )

    if didStartNewSession {
      appSession = AppSession()

      let deviceAttributes = await delegate.makeSessionDeviceAttributes()
      let userAttributes = delegate.makeUserAttributesPlacement()

      await withTaskGroup(of: Void.self) { [weak self] group in
        guard let self = self else {
          return
        }
        group.addTask {
          await Superwall.shared.track(InternalSuperwallEvent.SessionStart())
        }

        // Only track device attributes if we've already tracked app launch before.
        // This is because we track device attributes after the config is first fetched.
        // Otherwise we'd track it twice and it won't contain geo info here on cold app start.
        if self.didTrackAppLaunch {
          group.addTask {
            await Superwall.shared.track(
              InternalSuperwallEvent.DeviceAttributes(deviceAttributes: deviceAttributes)
            )
          }

          // Refresh only after we have a config and not on first app open.
          group.addTask { [weak self] in
            await self?.configManager.refreshConfiguration()
          }
        }
        group.addTask {
          await Superwall.shared.track(userAttributes)
        }
      }
    } else {
      appSession.endAt = nil
    }
  }

  private func trackAppLaunch() async {
    if didTrackAppLaunch {
      return
    }
    await Superwall.shared.track(InternalSuperwallEvent.AppLaunch())
    didTrackAppLaunch = true
    // Once per app open: the SDKs can only change with a new build.
    trackSDKEnvironment()
  }

  /// Tries the SDK list again. It isn't sent while event tracking is off, and an
  /// app that turns tracking on after every launch would otherwise never send it.
  func eventTrackingWasTurnedOn() {
    // Before then, the app launch sends it.
    if didTrackAppLaunch {
      trackSDKEnvironment()
    }
  }
}
