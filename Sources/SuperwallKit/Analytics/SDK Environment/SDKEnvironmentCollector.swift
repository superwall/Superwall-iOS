//
//  SDKEnvironmentCollector.swift
//  SuperwallKit
//
//  Created by Jake Mor on 23/10/2026.
//

import Foundation

/// Where ``SDKEnvironmentCollector`` looks. Tests point it at their own directories,
/// Info.plist and class names.
struct SDKEnvironmentSources {
  /// The directory holding the app's embedded `.framework` bundles.
  var frameworksDirectory: URL?
  /// The directory holding the app's resource bundles.
  var resourcesDirectory: URL?
  var infoDictionary: [String: Any]
  /// The Objective-C runtime names of the classes in the app's own code and
  /// embedded frameworks.
  var classNames: () -> LinkedCodeLogic.AppClassNames
  /// The modules of Apple's frameworks and Swift libraries, to leave out.
  var systemModules: () -> Set<String>

  static var live: SDKEnvironmentSources {
    let bundleURL = Bundle.main.bundleURL
    let frameworksURL = Bundle.main.privateFrameworksURL
    return SDKEnvironmentSources(
      frameworksDirectory: frameworksURL,
      // The app's root on iOS, and `Contents/Resources` on Mac Catalyst.
      resourcesDirectory: Bundle.main.resourceURL,
      infoDictionary: Bundle.main.infoDictionary ?? [:],
      classNames: {
        LinkedCodeLogic.appClassNames(bundleURL: bundleURL)
      },
      systemModules: LinkedCodeLogic.loadedSystemModules
    )
  }
}

/// What was found in the app, before any name is hashed for sending.
///
/// Most app opens only need ``sdkHash``, to see that nothing has changed. Hashing
/// every name is left to ``info()``, for when the event is going up.
struct SDKEnvironmentScan: Equatable {
  /// The third-party Swift modules with classes in the app's images.
  let swiftModules: [String]
  /// The third-party Objective-C class names in the app's images.
  let objcClassNames: [String]
  /// Every embedded `.framework`, sorted by name.
  let frameworks: [SDKEnvironmentInfo.EmbeddedBundle]
  /// Every `.bundle` resource bundle, sorted by name.
  let resourceBundles: [SDKEnvironmentInfo.EmbeddedBundle]
  let xcodeVersion: String?
  let buildSDKName: String?
  let minimumOSVersion: String?
  let hasTrackingUsageDescription: Bool
  let skAdNetworkItemCount: Int
  /// See `SDKEnvironmentLogic.sdkHash`.
  let sdkHash: String

  /// The event to send. The three lists of name hashes share one size limit: the
  /// modules and resource bundles, which are short, go first, and the class names
  /// get what's left.
  func info() -> SDKEnvironmentInfo {
    var remainingLength = SDKEnvironmentLogic.maxEncodedNameHashesLength
    let moduleHashes = SDKEnvironmentLogic.nameHashes(swiftModules, maxEncodedLength: remainingLength)
    remainingLength -= moduleHashes.encoded.count
    let resourceBundleHashes = SDKEnvironmentLogic.nameHashes(
      resourceBundles.map(\.name),
      maxEncodedLength: remainingLength
    )
    remainingLength -= resourceBundleHashes.encoded.count
    let classNameHashes = SDKEnvironmentLogic.nameHashes(objcClassNames, maxEncodedLength: remainingLength)

    return SDKEnvironmentInfo(
      swiftModules: moduleHashes,
      objcClassNames: classNameHashes,
      frameworks: Array(frameworks.prefix(SDKEnvironmentLogic.maxBundleCount)),
      frameworkCount: frameworks.count,
      resourceBundles: resourceBundleHashes,
      xcodeVersion: xcodeVersion,
      buildSDKName: buildSDKName,
      minimumOSVersion: minimumOSVersion,
      hasTrackingUsageDescription: hasTrackingUsageDescription,
      skAdNetworkItemCount: skAdNetworkItemCount,
      sdkHash: sdkHash
    )
  }
}

/// Scans the app once per process. A running app can't gain or lose an SDK, so
/// every later call reuses the first result.
actor SDKEnvironmentCollector {
  static let shared = SDKEnvironmentCollector(sources: .live)

  private let sources: SDKEnvironmentSources
  private var collection: Task<SDKEnvironmentScan, Never>?

  init(sources: SDKEnvironmentSources) {
    self.sources = sources
  }

  func scan() async -> SDKEnvironmentScan {
    if let collection = collection {
      return await collection.value
    }
    let sources = sources
    // Reading the bundles touches the disk and reading the class names takes a
    // few milliseconds, so keep it off the main thread.
    let collection = Task.detached(priority: .utility) {
      SDKEnvironmentLogic.scan(from: sources)
    }
    self.collection = collection
    return await collection.value
  }
}

enum SDKEnvironmentLogic {
  /// Bounds the event's size: apps with more embedded bundles than this are rare.
  static let maxBundleCount = 100
  static let maxStringLength = 100
  /// The most characters the event's encoded lists of name hashes can take between
  /// them: 24,576 hashes. The event goes up in a request of its own as
  /// uncompressed JSON, and the collector's limits aren't documented, so this
  /// stays well below anything a request might be held to.
  static let maxEncodedNameHashesLength = 256 * 1024
  /// How many bytes of each name's SHA-256 are kept.
  static let nameHashLength = 8
  /// ROT13("NSUserTrackingUsageDescription"), so the key never appears in the
  /// binary: App Store Connect scans for it and warns that the app may track. Kept
  /// here as well as in `PermissionHandler`, which isn't built on watchOS or tvOS.
  static let trackingUsageDescriptionKey = "AFHfreGenpxvatHfntrQrfpevcgvba".rot13()

  /// The event for the app at `sources`.
  static func collect(from sources: SDKEnvironmentSources) -> SDKEnvironmentInfo {
    return scan(from: sources).info()
  }

  static func scan(from sources: SDKEnvironmentSources) -> SDKEnvironmentScan {
    let frameworks = embeddedBundles(in: sources.frameworksDirectory, withExtension: "framework")
    let resourceBundles = embeddedBundles(in: sources.resourcesDirectory, withExtension: "bundle")
    let info = sources.infoDictionary
    let mainModules = LinkedCodeLogic.mainModuleNames(infoDictionary: info)
    let classNames = sources.classNames()
    let linked = LinkedCodeLogic.modulesAndObjCClassNames(
      in: classNames.all,
      excludedModules: mainModules,
      systemModules: sources.systemModules()
    )
    // The hash only looks at what a build always gives. Which system frameworks
    // are loaded, and which embedded frameworks the app has loaded itself, can
    // differ from one launch to the next.
    let alwaysLinked = LinkedCodeLogic.modulesAndObjCClassNames(
      in: classNames.linkedAtLaunch,
      excludedModules: mainModules,
      systemModules: []
    )

    return SDKEnvironmentScan(
      swiftModules: linked.modules,
      objcClassNames: linked.objcClassNames,
      frameworks: frameworks,
      resourceBundles: resourceBundles,
      xcodeVersion: string(info["DTXcode"]),
      buildSDKName: string(info["DTSDKName"]),
      minimumOSVersion: string(info["MinimumOSVersion"] ?? info["LSMinimumSystemVersion"]),
      hasTrackingUsageDescription: info[trackingUsageDescriptionKey] != nil,
      skAdNetworkItemCount: (info["SKAdNetworkItems"] as? [Any])?.count ?? 0,
      sdkHash: sdkHash(
        modules: alwaysLinked.modules,
        objcClassPrefixes: LinkedCodeLogic.objcPrefixesAndUnprefixedNames(in: alwaysLinked.objcClassNames),
        frameworks: frameworks,
        resourceBundles: resourceBundles
      )
    )
  }

  /// The SHA-256 of what tells the app's SDKs apart, over the full lists before any
  /// cap: the Swift modules and Objective-C class prefixes in the app's executable
  /// and the embedded frameworks it links, and the embedded frameworks and
  /// resource bundles on disk.
  ///
  /// It changes when an SDK is added or removed, or when an embedded framework's
  /// version changes. It doesn't change when the app only gains classes in a
  /// module or under a prefix it already has, which it does in most releases, or
  /// with which frameworks the app happens to have loaded itself. An Objective-C
  /// class with no prefix counts by its whole name, since SDKs such as `Branch`
  /// have those. Nothing else goes in: no app version or build, none of
  /// the build settings, and no paths, since the Simulator moves the app on every
  /// install. Each list is deduplicated and sorted by UTF-8 bytes, so the hash
  /// doesn't depend on the order things were found in.
  static func sdkHash(
    modules: [String],
    objcClassPrefixes: [String],
    frameworks: [SDKEnvironmentInfo.EmbeddedBundle],
    resourceBundles: [SDKEnvironmentInfo.EmbeddedBundle]
  ) -> String {
    func lines(_ bundles: [SDKEnvironmentInfo.EmbeddedBundle]) -> [String] {
      return bundles.map { [$0.name, $0.bundleId ?? "", $0.version ?? ""].joined(separator: "\t") }
    }
    let sections = [
      ("swift_modules", modules),
      ("objc_class_prefixes", objcClassPrefixes),
      ("embedded_frameworks", lines(frameworks)),
      ("resource_bundles", lines(resourceBundles))
    ]
    let text = sections
      .map { name, entries in
        ([name] + LinkedCodeLogic.sortedByUTF8(Set(entries))).joined(separator: "\n")
      }
      .joined(separator: "\n\n")
    return sha256Hex(text)
  }

  /// The first 8 bytes of the SHA-256 of the name's UTF-8 bytes.
  ///
  /// The name is hashed exactly as collected, with no salt and no normalization:
  /// the module name for a Swift class, the runtime name for an Objective-C class,
  /// and a bundle's directory name (without `.framework` or `.bundle`) or its
  /// `CFBundleIdentifier`. Superwall's catalog of known SDKs hashes names the same
  /// way, so the two have to stay in step.
  static func nameHash(_ name: String) -> [UInt8] {
    return Array((name.sha256() ?? []).prefix(nameHashLength))
  }

  static func encodedNameHash(_ name: String) -> String {
    return Data(nameHash(name)).base64EncodedString()
  }

  /// The names' hashes, deduplicated, sorted by byte order, concatenated and
  /// base64-encoded. Above the cap, the hashes that sort last are dropped. Hashes
  /// don't compress, so they aren't.
  static func nameHashes(
    _ names: [String],
    maxEncodedLength: Int = maxEncodedNameHashesLength
  ) -> SDKEnvironmentInfo.NameHashes {
    let distinctNames = Set(names)
    let hashes = Set(distinctNames.map(nameHash))
      .sorted { $0.lexicographicallyPrecedes($1) }
    // Base64 turns every 3 bytes into 4 characters.
    let maxHashCount = max(0, maxEncodedLength) / 4 * 3 / nameHashLength
    let kept = hashes.prefix(maxHashCount)
    return SDKEnvironmentInfo.NameHashes(
      encoded: Data(kept.joined()).base64EncodedString(),
      count: distinctNames.count,
      isTruncated: kept.count < hashes.count
    )
  }

  static func sha256Hex(_ string: String) -> String {
    return (string.sha256() ?? [])
      .map { String(format: "%02x", $0) }
      .joined()
  }

  /// The bundles with `pathExtension` directly inside `directory`, without Apple's
  /// or SuperwallKit's, sorted by name.
  ///
  /// Reads each bundle's Info.plist without loading its code.
  static func embeddedBundles(
    in directory: URL?,
    withExtension pathExtension: String
  ) -> [SDKEnvironmentInfo.EmbeddedBundle] {
    guard
      let directory = directory,
      let contents = try? FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: nil,
        options: .skipsHiddenFiles
      )
    else {
      return []
    }

    return contents
      .filter { $0.pathExtension == pathExtension }
      .compactMap { url -> SDKEnvironmentInfo.EmbeddedBundle? in
        let info = Bundle(url: url)?.infoDictionary ?? [:]
        // Not truncated: names and bundle IDs are hashed whole.
        let bundleId = (info["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let name = url.deletingPathExtension().lastPathComponent
        if isApple(bundleId: bundleId) || isSuperwall(bundleName: name) {
          return nil
        }
        return SDKEnvironmentInfo.EmbeddedBundle(
          name: name,
          bundleId: bundleId,
          version: string(info["CFBundleShortVersionString"])
        )
      }
      // Byte order, unlike a localized sort, doesn't change with the user's language.
      .sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
  }

  /// SuperwallKit's own framework when it's linked dynamically, and its resource
  /// bundle: `SuperwallKit_SuperwallKit` from Swift Package Manager, `SuperwallKit`
  /// from CocoaPods.
  static func isSuperwall(bundleName name: String) -> Bool {
    return LinkedCodeLogic.superwallModules.contains { module in
      name == module || name.hasPrefix(module + "_")
    }
  }

  /// Apple's frameworks live outside the app, except in a test host, where Xcode
  /// copies XCTest and its support frameworks into the app's Frameworks folder.
  /// Apple's embedded dylibs, such as the Swift back-deployment `libswift*`
  /// libraries, are never listed: only `.framework` and `.bundle` directories are.
  static func isApple(bundleId: String?) -> Bool {
    return bundleId?.hasPrefix("com.apple.") == true
  }

  private static func string(_ value: Any?) -> String? {
    guard
      let string = value as? String,
      !string.isEmpty
    else {
      return nil
    }
    return truncated(string)
  }

  static func truncated(_ string: String) -> String {
    return String(string.prefix(maxStringLength))
  }
}
