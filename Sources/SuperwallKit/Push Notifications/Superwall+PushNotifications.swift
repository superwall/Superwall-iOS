//
//  Superwall+PushNotifications.swift
//  SuperwallKit
//
//  Created by Brian Anglin on 27/10/2026.
//

import Foundation
import UserNotifications

// MARK: - Push Notifications
extension Superwall {
  /// Registers the device's APNs token with Superwall, so Superwall can send
  /// it push notifications.
  ///
  /// Call this from your app delegate whenever the system hands you a token.
  /// It's safe to call on every launch: an unchanged token isn't sent again.
  /// A token passed in before you've configured Superwall is kept until you
  /// do.
  ///
  /// ```swift
  /// func application(
  ///   _ application: UIApplication,
  ///   didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  /// ) {
  ///   Superwall.setPushToken(deviceToken)
  /// }
  /// ```
  ///
  /// The token is only sent to Superwall, and never appears in
  /// ``SuperwallDelegate/handleSuperwallEvent(withInfo:)-50exd``, user
  /// attributes or audience filters. Along with it, Superwall receives the
  /// notification permission the user has granted, which is checked again
  /// each time the app becomes active.
  ///
  /// The SDK doesn't swizzle your app delegate and doesn't request
  /// notification permission or register for remote notifications itself.
  ///
  /// - Parameter deviceToken: The token from
  ///   `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`.
  @objc(setPushToken:)
  public static func setPushToken(_ deviceToken: Data) {
    NotificationCallRouter.shared.setPushToken(deviceToken)
  }

  /// Stops Superwall sending push notifications to this device.
  ///
  /// The choice is remembered across launches, `reset()` and `identify(userId:)`
  /// until you call ``optInToNotifications()``. It doesn't change the
  /// system's notification permission.
  ///
  /// Superwall is told about the opt-out even while
  /// ``eventTrackingBehavior`` is ``EventTrackingBehavior/none``, if the
  /// device's token was sent to it before.
  @objc
  public static func optOutOfNotifications() {
    NotificationCallRouter.shared.setEnabled(false)
  }

  /// Lets Superwall send push notifications to this device again after
  /// ``optOutOfNotifications()``.
  ///
  /// Devices are opted in by default, so you only need this to undo an
  /// opt-out.
  @objc
  public static func optInToNotifications() {
    NotificationCallRouter.shared.setEnabled(true)
  }

  // tvOS has no notification responses: its notifications only badge the app icon.
  #if !os(tvOS)
  /// Tells Superwall the user opened a notification, so it can measure the
  /// notifications it sends.
  ///
  /// Call this from your `UNUserNotificationCenterDelegate`. Notifications
  /// that Superwall didn't send are ignored, so you can pass every response
  /// in. One passed in before you've configured Superwall is kept until you
  /// do:
  ///
  /// ```swift
  /// func userNotificationCenter(
  ///   _ center: UNUserNotificationCenter,
  ///   didReceive response: UNNotificationResponse
  /// ) async {
  ///   Superwall.handleNotificationResponse(response)
  /// }
  /// ```
  ///
  /// Dismissals (`UNNotificationDismissActionIdentifier`) aren't counted as
  /// opens.
  ///
  /// - Parameter response: The user's response to the notification.
  @objc(handleNotificationResponse:)
  public static func handleNotificationResponse(_ response: UNNotificationResponse) {
    if response.actionIdentifier == UNNotificationDismissActionIdentifier {
      return
    }
    guard let open = NotificationTokenLogic.notificationOpen(
      fromUserInfo: response.notification.request.content.userInfo,
      openedAt: Date()
    ) else {
      return
    }
    NotificationCallRouter.shared.trackOpen(open)
  }
  #endif
}
