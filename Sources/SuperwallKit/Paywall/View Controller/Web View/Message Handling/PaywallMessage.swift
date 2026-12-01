//
//  File.swift
//  
//
//  Created by brian on 7/27/21.
//
// swiftlint:disable function_body_length file_length

#if canImport(WebKit)
import Foundation

/*

  Events conform to a descriminiating union

{
  "event_name": "close",
},

{
  "event_name": "open_url",
  "url": "https://example.com",
  "browser_type": "payment_sheet" // optional
}

*/

struct WrappedPaywallMessages: Decodable {
  var version: Int = 1
  var payload: PayloadMessages
}

struct PayloadMessages: Decodable {
  var messages: [PaywallMessage]

  private enum CodingKeys: String, CodingKey {
    case messages = "events"
  }
}

extension PayloadMessages {
  /// Decodes each message on its own, so one the SDK can't read costs only itself.
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let results = try container.decode([DecodedMessage].self, forKey: .messages)
    messages = results.compactMap { result in
      switch result.message {
      case .success(let message):
        return message
      case .failure(let error):
        Logger.debug(
          logLevel: .warn,
          scope: .paywallViewController,
          message: "Skipped a paywall message that couldn't be decoded",
          error: error
        )
        return nil
      }
    }
  }

  private struct DecodedMessage: Decodable {
    let message: Result<PaywallMessage, Error>

    init(from decoder: Decoder) {
      message = Result { try PaywallMessage(from: decoder) }
    }
  }
}

/// What a page says about the teleport it opens with `open_url_external`, from pages that send it.
struct TeleportOpening: Equatable {
  let teleportId: String?
  let productId: String?
  let shouldDismiss: Bool?

  var isEmpty: Bool {
    teleportId == nil && productId == nil && shouldDismiss == nil
  }
}

// swiftlint:disable:next type_body_length
enum PaywallMessage: Decodable, Equatable {
  case onReady(paywallJsVersion: String)
	case templateParamsAndUserAttributes
  case close
  case restore
  case openUrl(_ url: URL)
  case openUrlInSafari(
    _ url: URL,
    drawsWaitingScreen: Bool = false,
    isTeleport: Bool = false,
    teleport: TeleportOpening? = nil
  )
  case teleportWatchStart(TeleportReturnCover.Watch)
  case teleportWatchEnd
  case openPaymentSheet(_ url: URL)
  case openDeepLink(url: URL)
  case purchase(productId: String, shouldDismiss: Bool, product: String? = nil)
  case custom(data: String)
  case customPlacement(name: String, params: JSON)
  case userAttributesUpdated(attributes: JSON)
  case initiateWebCheckout(contextId: String)
  case stripeCheckoutStart(checkoutContextId: String, productId: String)
  case stripeCheckoutComplete(
    checkoutContextId: String,
    productId: String,
    shouldDismiss: Bool?
  )
  case stripeCheckoutSubmit(checkoutContextId: String, productId: String)
  case stripeCheckoutFail(checkoutContextId: String, productId: String)
  case stripeCheckoutAbandon(checkoutContextId: String, productId: String)
  case customCheckoutStart(productId: String, customTransactionId: String)
  case customCheckoutComplete(
    productId: String,
    customTransactionId: String,
    shouldDismiss: Bool
  )
  case customCheckoutAbandon(productId: String, reason: CustomStoreCheckout.AbandonReason)
  case customCheckoutFail(productId: String, message: String)
  case requestStoreReview(ReviewType)
  case requestPermission(permissionType: PermissionType, requestId: String)
  case requestCallback(
    requestId: String,
    name: String,
    behavior: CustomCallbackBehavior,
    variables: JSON?
  )
  case hapticFeedback(hapticType: String)
  case pageView(PageViewData)

  // All cases below here are sent from device to paywall
  case paywallClose
  case paywallOpen

  case restoreStart
  case restoreFail(String)
  case restoreComplete

  case transactionRestore
  case transactionStart
  case transactionComplete(
    trialEndDate: Date?,
    productIdentifier: String,
    didStartFreeTrial: Bool,
    product: String? = nil
  )
  case transactionFail
  case transactionAbandon
  case transactionTimeout

  // swiftlint:disable:next enum_case_associated_values_count
  case scheduleNotification(
    type: LocalNotificationType,
    title: String,
    subtitle: String?,
    body: String,
    delay: Milliseconds
  )

  private enum MessageTypes: String, Decodable {
    case onReady = "ping"
    case close
    case restore
    case openUrl = "open_url"
    case openUrlInSafari = "open_url_external"
    case teleportWatchStart = "teleport_watch_start"
    case teleportWatchEnd = "teleport_watch_end"
    case openDeepLink = "open_deep_link"
    case purchase
    case custom
    case customPlacement = "custom_placement"
    case userAttributesUpdated = "user_attribute_updated"
    case initiateWebCheckout = "initiate_web_checkout"
    case stripeCheckoutStart = "stripe_checkout_start"
    case stripeCheckoutComplete = "stripe_checkout_complete"
    case stripeCheckoutSubmit = "stripe_checkout_submit"
    case stripeCheckoutFail = "stripe_checkout_fail"
    case stripeCheckoutAbandon = "stripe_checkout_abandon"
    case customCheckoutStart = "custom_checkout_start"
    case customCheckoutComplete = "custom_checkout_complete"
    case customCheckoutAbandon = "custom_checkout_abandon"
    case customCheckoutFail = "custom_checkout_fail"
    case requestStoreReview = "request_store_review"
    case scheduleNotification = "schedule_notification"
    case requestPermission = "request_permission"
    case requestCallback = "request_callback"
    case hapticFeedback = "haptic_feedback"
    case pageView = "page_view"
  }

  // Everyone write to eventName, other may use the remaining keys
  // Note: JSONDecoder.fromSnakeCase converts snake_case keys to camelCase automatically
  private enum CodingKeys: String, CodingKey {
    case messageType = "eventName"
    case productId = "productIdentifier"
    case product
    case shouldDismiss
    case url
    case link
    case data
    case version
    case name
    case params
    case attributes
    case reviewType
    case browserType
    case waitingScreen
    case teleport
    case teleportId
    case teleportStatusUrl
    case checkoutStatusUrl
    case publicApiKey
    case checkoutContextId
    case customTransactionId
    case message
    case reason
    case type
    case title
    case subtitle
    case body
    case delay
    case permissionType
    case requestId
    case behavior
    case variables
    case hapticType
  }

  enum PaywallMessageError: Error {
    case decoding(String)
  }

  // swiftlint:disable:next function_body_length cyclomatic_complexity
  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    if let messageType = try? values.decode(MessageTypes.self, forKey: .messageType) {
      switch messageType {
      case .close:
        self = .close
        return
      case .onReady:
        let version = try values.decode(String.self, forKey: .version)
        self = .onReady(paywallJsVersion: version)
        return
      case .purchase:
        if let productId = try? values.decode(String.self, forKey: .productId) {
          let shouldDismiss = try values.decodeIfPresent(Bool.self, forKey: .shouldDismiss) ?? true
          let product = try? values.decode(String.self, forKey: .product)
          self = .purchase(productId: productId, shouldDismiss: shouldDismiss, product: product)
          return
        }
      case .restore:
        self = .restore
        return
      case .openUrl:
        if let urlString = try? values.decode(String.self, forKey: .url),
          let url = URL(string: urlString) {
          let browserType = try? values.decode(String.self, forKey: .browserType)
          #if os(visionOS)
            // On visionOS, always use openUrl instead of payment sheet
            self = .openUrl(url)
          #else
            self = browserType == "payment_sheet" ? .openPaymentSheet(url) : .openUrl(url)
          #endif
          return
        }
      case .openUrlInSafari:
        if let urlString = try? values.decode(String.self, forKey: .url),
          let url = URL(string: urlString) {
          let waitingScreen = (try? values.decodeIfPresent(Bool.self, forKey: .waitingScreen)) ?? false
          let teleport = (try? values.decodeIfPresent(Bool.self, forKey: .teleport)) ?? false
          let opening = TeleportOpening(
            teleportId: try? values.decodeIfPresent(String.self, forKey: .teleportId),
            productId: try? values.decodeIfPresent(String.self, forKey: .productId),
            shouldDismiss: try? values.decodeIfPresent(Bool.self, forKey: .shouldDismiss)
          )
          self = .openUrlInSafari(
            url,
            drawsWaitingScreen: waitingScreen,
            isTeleport: teleport,
            teleport: teleport && !opening.isEmpty ? opening : nil
          )
          return
        }
      case .teleportWatchStart:
        if let teleportId = try? values.decode(String.self, forKey: .teleportId),
          let teleportStatusUrl = try? values.decode(URL.self, forKey: .teleportStatusUrl),
          let publicApiKey = try? values.decode(String.self, forKey: .publicApiKey) {
          self = .teleportWatchStart(
            TeleportReturnCover.Watch(
              teleportId: teleportId,
              teleportStatusUrl: teleportStatusUrl,
              checkoutStatusUrl: try? values.decodeIfPresent(URL.self, forKey: .checkoutStatusUrl),
              publicApiKey: publicApiKey
            )
          )
          return
        }
      case .teleportWatchEnd:
        self = .teleportWatchEnd
        return
      case .openDeepLink:
        if let urlString = try? values.decode(String.self, forKey: .link),
          let url = URL(string: urlString) {
          self = .openDeepLink(url: url)
          return
        }
      case .custom:
        if let dataString = try? values.decode(String.self, forKey: .data) {
          self = .custom(data: dataString)
          return
        }
      case .customPlacement:
        if let name = try? values.decode(String.self, forKey: .name),
          let params = try? values.decode(JSON.self, forKey: .params) {
          self = .customPlacement(name: name, params: params)
          return
        }
      case .userAttributesUpdated:
        if let attributes = try? values.decode(JSON.self, forKey: .attributes) {
          self = .userAttributesUpdated(attributes: attributes)
          return
        }
      case .initiateWebCheckout:
        if let checkoutContextId = try? values.decode(String.self, forKey: .checkoutContextId) {
          self = .initiateWebCheckout(contextId: checkoutContextId)
          return
        }
      case .stripeCheckoutStart:
        if let checkoutContextId = try? values.decode(String.self, forKey: .checkoutContextId),
          let productId = try? values.decode(String.self, forKey: .productId) {
          self = .stripeCheckoutStart(
            checkoutContextId: checkoutContextId,
            productId: productId
          )
          return
        }
      case .stripeCheckoutComplete:
        if let checkoutContextId = try? values.decode(String.self, forKey: .checkoutContextId),
          let productId = try? values.decode(String.self, forKey: .productId) {
          let shouldDismiss = try? values.decodeIfPresent(Bool.self, forKey: .shouldDismiss)
          self = .stripeCheckoutComplete(
            checkoutContextId: checkoutContextId,
            productId: productId,
            shouldDismiss: shouldDismiss
          )
          return
        }
      case .stripeCheckoutSubmit:
        if let checkoutContextId = try? values.decode(String.self, forKey: .checkoutContextId),
          let productId = try? values.decode(String.self, forKey: .productId) {
          self = .stripeCheckoutSubmit(
            checkoutContextId: checkoutContextId,
            productId: productId
          )
          return
        }
      case .stripeCheckoutFail:
        if let checkoutContextId = try? values.decode(String.self, forKey: .checkoutContextId),
          let productId = try? values.decode(String.self, forKey: .productId) {
          self = .stripeCheckoutFail(
            checkoutContextId: checkoutContextId,
            productId: productId
          )
          return
        }
      case .stripeCheckoutAbandon:
        if let checkoutContextId = try? values.decode(String.self, forKey: .checkoutContextId),
          let productId = try? values.decode(String.self, forKey: .productId) {
          self = .stripeCheckoutAbandon(
            checkoutContextId: checkoutContextId,
            productId: productId
          )
          return
        }
      case .customCheckoutStart:
        if let productId = try? values.decode(String.self, forKey: .productId),
          let customTransactionId = try? values.decode(String.self, forKey: .customTransactionId) {
          self = .customCheckoutStart(productId: productId, customTransactionId: customTransactionId)
          return
        }
      case .customCheckoutComplete:
        if let productId = try? values.decode(String.self, forKey: .productId),
          let customTransactionId = try? values.decode(String.self, forKey: .customTransactionId) {
          let shouldDismiss = (try? values.decodeIfPresent(Bool.self, forKey: .shouldDismiss)) ?? true
          self = .customCheckoutComplete(
            productId: productId,
            customTransactionId: customTransactionId,
            shouldDismiss: shouldDismiss
          )
          return
        }
      case .customCheckoutAbandon:
        if let productId = try? values.decode(String.self, forKey: .productId) {
          // A missing or unknown reason counts as the buyer's.
          let reason = (try? values.decodeIfPresent(String.self, forKey: .reason))
            .flatMap(CustomStoreCheckout.AbandonReason.init(rawValue:)) ?? .buyer
          self = .customCheckoutAbandon(productId: productId, reason: reason)
          return
        }
      case .customCheckoutFail:
        if let productId = try? values.decode(String.self, forKey: .productId) {
          let message = (try? values.decodeIfPresent(String.self, forKey: .message)) ?? ""
          self = .customCheckoutFail(productId: productId, message: message)
          return
        }
      case .requestStoreReview:
        if let reviewType = try? values.decode(ReviewType.self, forKey: .reviewType) {
          self = .requestStoreReview(reviewType)
          return
        }
      case .scheduleNotification:
        if let type = try? values.decode(LocalNotificationType.self, forKey: .type),
          let title = try? values.decode(String.self, forKey: .title),
          let body = try? values.decode(String.self, forKey: .body),
          let delay = try? values.decode(Milliseconds.self, forKey: .delay) {
          let subtitle = try values.decodeIfPresent(String.self, forKey: .subtitle)
          self = .scheduleNotification(
            type: type,
            title: title,
            subtitle: subtitle,
            body: body,
            delay: delay
          )
          return
        }
      case .requestPermission:
        if let permissionType = try? values.decode(PermissionType.self, forKey: .permissionType),
          let requestId = try? values.decode(String.self, forKey: .requestId) {
          self = .requestPermission(permissionType: permissionType, requestId: requestId)
          return
        }
      case .requestCallback:
        if let requestId = try? values.decode(String.self, forKey: .requestId),
          let name = try? values.decode(String.self, forKey: .name),
          let behavior = try? values.decode(CustomCallbackBehavior.self, forKey: .behavior) {
          let variables = try? values.decode(JSON.self, forKey: .variables)
          self = .requestCallback(
            requestId: requestId,
            name: name,
            behavior: behavior,
            variables: variables
          )
          return
        }
      case .hapticFeedback:
        if let hapticType = try? values.decode(String.self, forKey: .hapticType) {
          self = .hapticFeedback(hapticType: hapticType)
          return
        }
      case .pageView:
        if let data = try? PageViewData(from: decoder) {
          self = .pageView(data)
          return
        }
      }
    }

    throw PaywallMessageError.decoding("Whoops! \(dump(values))")
  }
}
#endif
