//
//  WKWebView+CallAsyncJavaScript.swift
//  SuperwallKit
//

#if canImport(WebKit)
import WebKit

extension WKWebView {
  /// Calls `callAsyncJavaScript` through its Objective-C method instead of the
  /// Swift overlay.
  ///
  /// With the iOS 26 and macOS 26 SDKs, the Swift overlay version of
  /// `callAsyncJavaScript(_:arguments:in:in:completionHandler:)` lives in
  /// `/usr/lib/swift/libswiftWebKit.dylib`, which only ships with iOS 26 and
  /// macOS 26. Calling it makes apps link that library, so they fail to launch on
  /// earlier versions with "Library not loaded: /usr/lib/swift/libswiftWebKit.dylib".
  /// The Objective-C method has been available since iOS 14 and macOS 11.
  @MainActor
  func swCallAsyncJavaScript(
    _ functionBody: String,
    arguments: [String: Any] = [:],
    in frame: WKFrameInfo?,
    in contentWorld: WKContentWorld,
    completionHandler: ((Result<Any?, Error>) -> Void)? = nil
  ) {
    __callAsyncJavaScript(
      functionBody,
      arguments: arguments,
      inFrame: frame,
      in: contentWorld
    ) { result, error in
      if let error {
        completionHandler?(.failure(error))
      } else {
        completionHandler?(.success(result))
      }
    }
  }
}
#endif
