//
//  File.swift
//  
//
//  Created by Yusuf Tör on 06/12/2022.
//

import UIKit
import Combine
@testable import SuperwallKit

final class PaywallViewControllerMock: PaywallViewController {
  var shouldPresent = false

  override func present(
    on presenter: UIViewController,
    request: PresentationRequest,
    paywall: Paywall,
    unsavedOccurrence: TriggerAudienceOccurrence?,
    presentationStyleOverride: PaywallPresentationStyle?,
    paywallStatePublisher: PassthroughSubject<PaywallState, Never>,
    completion: @escaping (Bool) -> Void
  ) {
    completion(shouldPresent)
  }
  
  /// When true, alerts are recorded in `alertTitles` and closed straight away instead of shown.
  var recordsAlerts = false
  private(set) var alertTitles: [String?] = []

  override func presentAlert(
    title: String? = nil,
    message: String? = nil,
    actionTitle: String? = nil,
    closeActionTitle: String = "Done",
    action: (() -> Void)? = nil,
    onClose: (() -> Void)? = nil
  ) {
    if !recordsAlerts {
      super.presentAlert(
        title: title,
        message: message,
        actionTitle: actionTitle,
        closeActionTitle: closeActionTitle,
        action: action,
        onClose: onClose
      )
      return
    }
    alertTitles.append(title)
    onClose?()
  }

  func setPresentationStyleForTesting(_ style: PaywallPresentationStyle) {
    setValue(style, forKey: "presentationStyle")
  }
}
