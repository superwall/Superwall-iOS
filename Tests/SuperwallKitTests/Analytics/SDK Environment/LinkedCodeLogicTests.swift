//
//  LinkedCodeLogicTests.swift
//  SuperwallKit
//
//  Created by Jake Mor on 23/10/2026.
//

import Foundation
import MachO
import Testing
@testable import SuperwallKit

struct LinkedCodeLogicTests {
  // MARK: - Swift modules

  // Each form was seen in a real app's class list.
  @Test(arguments: [
    ("PhotoFilter.FilterAttribute", "PhotoFilter"),
    ("Nuke.ImagePipeline.Configuration", "Nuke"),
    ("_TtC11PhotoFilterP33_3ACE56F68848EA33F46463A61355926A19ResourceBundleClass", "PhotoFilter"),
    ("_TtCC12SuperwallKit12_ASN1Decoder5State", "SuperwallKit"),
    ("_TtCCC15CIFilterFactory4CIFF13AreaHistogramP33_24EDFC460F02D9468C447F4A6B8CDB5833Filter", "CIFilterFactory"),
    ("_TtCV9Superwall20RootTabBarVisibility10Controller", "Superwall"),
    ("_TtCO4Nuke13ImageDecoders7Default", "Nuke"),
    ("_TtCFIZvC5Kanna12CloudSessionP33_C4A82E79DFB68FFA9B495AD3890996D811noRedirects", "Kanna"),
    ("_TtCs12_SwiftObject", "Swift"),
    ("_TtCSo8NSObject4Foo", "__C")
  ])
  func swiftModule_isParsedFromEachNameForm(name: String, module: String) {
    #expect(LinkedCodeLogic.swiftModule(ofClassName: name) == module)
  }

  @Test(arguments: [
    "FIRApp", "AppsFlyerLib", "_TtC99Short", "_TtC", ".Leading", "_Tt",
    // More digits than an `Int` holds.
    "_TtC99999999999999999999Foo", "_TtC" + String(repeating: "9", count: 400)
  ])
  func swiftModule_isNilForObjectiveCAndMalformedNames(name: String) {
    #expect(LinkedCodeLogic.swiftModule(ofClassName: name) == nil)
  }

  // MARK: - Objective-C prefixes

  @Test(arguments: [
    ("FIRApp", "FIR"),
    ("GULAppDelegateSwizzler", "GUL"),
    ("TTSDKHTTPClient", "TTSDKHTTP")
  ])
  func objcPrefix_isTheCapitalsBeforeTheFirstWord(name: String, prefix: String) {
    #expect(LinkedCodeLogic.objcPrefix(ofClassName: name) == prefix)
  }

  @Test(arguments: ["Branch", "AppsFlyerLib", "URL", "FIRCLS", "_PrivateThing"])
  func objcPrefix_isNilWithoutTwoLeadingCapitals(name: String) {
    #expect(LinkedCodeLogic.objcPrefix(ofClassName: name) == nil)
  }

  // MARK: - Filtering

  @Test func modulesAndObjCClassNames_leaveOutTheAppAndSuperwall() {
    let classNames = [
      "MyApp.ContentView", "_TtC5MyAppP33_0123456789ABCDEF0123456789ABCDEF4Item",
      "SuperwallKit.PaywallViewController", "Superscript.Evaluator",
      "SWKPaywallInfo", "SWKProduct", "SWKURLHandler", "SWKeychainStore",
      "Mixpanel.MixpanelInstance", "RevenueCat.PurchasesOrchestrator", "Mixpanel.Flush",
      "FIRApp", "FIRCLSReport", "Branch", "FIRApp",
      "Firebase_FirebaseCrashlytics_SWIFTPM_MODULE_BUNDLER_FINDER"
    ]

    let linked = LinkedCodeLogic.modulesAndObjCClassNames(
      in: classNames,
      excludedModules: ["MyApp"],
      systemModules: []
    )

    #expect(linked.modules == ["Mixpanel", "RevenueCat"])
    // `SWKeychainStore` has the prefix `SW`, so it's someone else's.
    #expect(linked.objcClassNames == [
      "Branch", "FIRApp", "FIRCLSReport", "Firebase_FirebaseCrashlytics_SWIFTPM_MODULE_BUNDLER_FINDER",
      "SWKeychainStore"
    ])
  }

  @Test func modulesAndObjCClassNames_leaveOutAppleAndToolchainNames() {
    let systemModules = Set(
      [
        "Foundation", "SwiftUI", "Combine", "UIKit", "StoreKit", "WebKit"
      ].map { "/System/Library/Frameworks/\($0).framework/\($0)" }
        .compactMap(LinkedCodeLogic.systemModule(atImagePath:))
        + ["/usr/lib/swift/libswiftObservation.dylib"].compactMap(LinkedCodeLogic.systemModule(atImagePath:))
    )
    let appleSwiftClasses = [
      "Foundation.Foo", "SwiftUI.HostingThing", "Combine.Sink", "Observation.Registrar",
      "UIKit.Helper", "StoreKit.Thing", "WebKit.Thing", "Swift.Thing",
      "_Concurrency.Thing", "_StringProcessing.Thing", "_SwiftUI_Private.Thing",
      "_TtCs12_SwiftObject", "_TtCSo6UIView5Inner"
    ]
    let underscored = (0..<3).map { "_UIPrivateThing\($0)" }

    let thirdParty = ["Adjust.Tracker", "ADJThing", "ADJOther", "Adjust"]

    let linked = LinkedCodeLogic.modulesAndObjCClassNames(
      in: appleSwiftClasses + underscored + thirdParty,
      excludedModules: [],
      systemModules: systemModules
    )

    #expect(linked.modules == ["Adjust"])
    #expect(linked.objcClassNames == ["ADJOther", "ADJThing", "Adjust"])
  }

  // Apple's own classes aren't in the app's images, so a class there with one of
  // Apple's prefixes is an SDK's. Each of these is a real one.
  @Test func modulesAndObjCClassNames_keepSDKClassesThatShareApplesPrefixes() {
    let classNames = ["MTLModel", "AVUser", "CKComponent", "UICKeyChainStore", "WKWebViewJavascriptBridge"]

    let linked = LinkedCodeLogic.modulesAndObjCClassNames(
      in: classNames,
      excludedModules: [],
      systemModules: []
    )

    #expect(linked.objcClassNames == LinkedCodeLogic.sortedByUTF8(classNames))
  }

  @Test func objcPrefixesAndUnprefixedNames_groupClassesByPrefix() {
    let keys = LinkedCodeLogic.objcPrefixesAndUnprefixedNames(
      in: ["FIRApp", "FIRMessaging", "GULAppDelegateSwizzler", "Branch", "PodsDummy_Adjust", "FIRCLS"]
    )

    #expect(keys == ["Branch", "FIR", "FIRCLS", "GUL", "PodsDummy_Adjust"])
  }

  @Test(arguments: [
    ("/System/Library/Frameworks/SwiftUI.framework/SwiftUI", "SwiftUI"),
    (
      "/Library/Developer/CoreSimulator/Volumes/iOS_23A343/Library/Developer/CoreSimulator/Profiles/Runtimes/"
        + "iOS 26.0.simruntime/Contents/Resources/RuntimeRoot/System/Library/Frameworks/UIKit.framework/UIKit",
      "UIKit"
    ),
    ("/System/iOSSupport/System/Library/Frameworks/UIKit.framework/Versions/A/UIKit", "UIKit"),
    ("/usr/lib/swift/libswift_Concurrency.dylib", "_Concurrency"),
    ("/usr/lib/swift/libswiftObservation.dylib", "Observation"),
    ("/usr/lib/swift/libswiftCore.dylib", "Swift")
  ])
  func systemModule_isReadFromApplesImagePaths(path: String, module: String) {
    #expect(LinkedCodeLogic.systemModule(atImagePath: path) == module)
  }

  @Test func systemModule_isNilForTheAppsImages() {
    let app = "/private/var/containers/Bundle/Application/1234/My.app"
    #expect(LinkedCodeLogic.systemModule(atImagePath: "\(app)/My") == nil)
    #expect(LinkedCodeLogic.systemModule(atImagePath: "\(app)/Frameworks/Mixpanel.framework/Mixpanel") == nil)
    #expect(LinkedCodeLogic.systemModule(atImagePath: "/usr/lib/libobjc.A.dylib") == nil)
  }

  // An app can't use a private framework's types, and each of these shares its
  // name with an SDK.
  @Test(arguments: ["Sentry", "Sharing", "Airship"])
  func systemModule_isNilForApplesPrivateFrameworks(name: String) {
    let path = "/System/Library/PrivateFrameworks/\(name).framework/\(name)"

    #expect(LinkedCodeLogic.systemModule(atImagePath: path) == nil)
  }

  @Test func loadedSystemModules_coverTheProcesssAppleFrameworks() {
    let modules = LinkedCodeLogic.loadedSystemModules()
    #expect(modules.isSuperset(of: ["Foundation", "UIKit", "Swift"]))
  }

  // MARK: - Class names

  @Test func appClassNames_readTheImagesInsideTheBundle() {
    let testBundle = Bundle(for: AppSessionManagerTests.self).bundleURL

    let names = LinkedCodeLogic.appClassNames(bundleURL: testBundle)

    #expect(names.linkedAtLaunch.contains("SuperwallKitTests.AppSessionManagerTests"))
    #expect(!names.loadedLater.contains("SuperwallKitTests.AppSessionManagerTests"))
  }

  @Test func appClassNames_readImagesNestedInTheBundle() {
    let testBundle = Bundle(for: AppSessionManagerTests.self).bundleURL

    // The test bundle sits inside its parent like an embedded framework.
    let names = LinkedCodeLogic.appClassNames(bundleURL: testBundle.deletingLastPathComponent())

    #expect(names.loadedLater.contains("SuperwallKitTests.AppSessionManagerTests"))
    #expect(!names.linkedAtLaunch.contains("SuperwallKitTests.AppSessionManagerTests"))
  }

  // An app split into its own frameworks links its SDKs into those.
  @Test func classNames_countFrameworksTheExecutableLinksAsLinkedAtLaunch() {
    let images = [
      LinkedCodeLogic.LoadedImage(
        relativePath: "MyApp",
        classNames: ["MyApp.AppDelegate"],
        linkedLibraries: ["@rpath/MyApp.debug.dylib"]
      ),
      LinkedCodeLogic.LoadedImage(
        relativePath: "MyApp.debug.dylib",
        classNames: ["MyApp.HomeModel"],
        linkedLibraries: ["@rpath/Features.framework/Features", "@rpath/NotEmbedded.framework/NotEmbedded"]
      ),
      LinkedCodeLogic.LoadedImage(
        relativePath: "Frameworks/Features.framework/Features",
        classNames: ["Mixpanel.MixpanelInstance"],
        // Links the executable's dylib back, which mustn't go round forever.
        linkedLibraries: ["@rpath/Core.framework/Core", "@rpath/MyApp.debug.dylib"]
      ),
      LinkedCodeLogic.LoadedImage(
        relativePath: "Frameworks/Core.framework/Core",
        classNames: ["FIRApp"]
      ),
      LinkedCodeLogic.LoadedImage(
        relativePath: "Frameworks/Plugin.framework/Plugin",
        classNames: ["Checkout.Session"],
        linkedLibraries: ["@rpath/PluginSupport.framework/PluginSupport"]
      ),
      LinkedCodeLogic.LoadedImage(
        relativePath: "Frameworks/PluginSupport.framework/PluginSupport",
        classNames: ["CKOCardView"]
      )
    ]

    let names = LinkedCodeLogic.classNames(in: images)

    #expect(
      Set(names.linkedAtLaunch) == ["MyApp.AppDelegate", "MyApp.HomeModel", "Mixpanel.MixpanelInstance", "FIRApp"]
    )
    // Nothing the executable links leads to these, so the app loaded them itself.
    #expect(Set(names.loadedLater) == ["Checkout.Session", "CKOCardView"])
  }

  @Test(arguments: [
    ("Frameworks/Mixpanel.framework/Mixpanel", "Mixpanel.framework/Mixpanel"),
    ("@rpath/Mixpanel.framework/Mixpanel", "Mixpanel.framework/Mixpanel"),
    ("@executable_path/Frameworks/Mixpanel.framework/Mixpanel", "Mixpanel.framework/Mixpanel"),
    ("@loader_path/../Mixpanel.framework/Mixpanel", "Mixpanel.framework/Mixpanel"),
    ("Contents/Frameworks/Mixpanel.framework/Versions/A/Mixpanel", "Mixpanel.framework/Mixpanel"),
    ("@rpath/Mixpanel.framework/Versions/A/Mixpanel", "Mixpanel.framework/Mixpanel"),
    ("Frameworks/libFeatures.dylib", "libFeatures.dylib"),
    ("@rpath/libFeatures.dylib", "libFeatures.dylib"),
    ("MyApp.debug.dylib", "MyApp.debug.dylib")
  ])
  func imageKey_matchesAnImagesPathToItsInstallName(path: String, key: String) {
    #expect(LinkedCodeLogic.imageKey(ofPath: path) == key)
  }

  @Test func linkedLibraries_readTheLibrariesALoadedImageLinks() throws {
    let (index, path) = try testBundleImage()

    let libraries = LinkedCodeLogic.linkedLibraries(ofImageAt: index, path: path)

    // This file imports Testing, so the test bundle links it.
    #expect(libraries.map(LinkedCodeLogic.imageKey).contains("Testing.framework/Testing"))
    // The system's libraries are left out.
    #expect(libraries.allSatisfy { $0.hasPrefix("@") })
  }

  // A library unloaded on another thread moves the images after it down the list.
  @Test func linkedLibraries_readNothingFromAnotherImagesHeader() throws {
    let (index, path) = try testBundleImage()
    let otherIndex = try #require((0..<_dyld_image_count()).first { $0 != index })

    #expect(LinkedCodeLogic.linkedLibraries(ofImageAt: otherIndex, path: path).isEmpty)
    #expect(LinkedCodeLogic.linkedLibraries(ofImageAt: _dyld_image_count(), path: path).isEmpty)
  }

  @Test(arguments: [
    (UInt32(0xc), "@rpath/Mixpanel.framework/Mixpanel"),
    (UInt32(0x8000_0018), "@rpath/Weak.framework/Weak"),
    (UInt32(0x8000_001f), "@rpath/Reexported.framework/Reexported"),
    (UInt32(0x8000_0023), "@rpath/Upward.framework/Upward")
  ])
  func linkedLibrary_readsTheNameFromALinkingLoadCommand(command: UInt32, name: String) {
    let bytes = dylibCommand(command, name: name)

    #expect(bytes.withUnsafeBytes(LinkedCodeLogic.linkedLibrary(inLoadCommand:)) == name)
  }

  @Test func linkedLibrary_isNilForOtherLoadCommands() {
    // `LC_ID_DYLIB` has the same layout, and names the image itself.
    let ownName = dylibCommand(0xd, name: "@rpath/Mixpanel.framework/Mixpanel")
    // `LC_LAZY_LOAD_DYLIB` is only loaded when it's first used.
    let lazy = dylibCommand(0x20, name: "@rpath/Lazy.framework/Lazy")
    let tooShort = Array(dylibCommand(0xc, name: "").prefix(8))

    #expect(ownName.withUnsafeBytes(LinkedCodeLogic.linkedLibrary(inLoadCommand:)) == nil)
    #expect(lazy.withUnsafeBytes(LinkedCodeLogic.linkedLibrary(inLoadCommand:)) == nil)
    #expect(tooShort.withUnsafeBytes(LinkedCodeLogic.linkedLibrary(inLoadCommand:)) == nil)
  }

  @Test func linkedLibrary_neverReadsPastTheCommand() {
    let unterminated = dylibCommand(0xc, name: "@rpath/A.framework/A", terminated: false)
    let nameOutside = dylibCommand(0xc, name: "@rpath/A.framework/A", nameOffset: 4096)

    #expect(unterminated.withUnsafeBytes(LinkedCodeLogic.linkedLibrary(inLoadCommand:)) == "@rpath/A.framework/A")
    #expect(nameOutside.withUnsafeBytes(LinkedCodeLogic.linkedLibrary(inLoadCommand:)) == nil)
  }

  @Test(arguments: [
    ("MyApp", true),
    ("MyApp.debug.dylib", true),
    ("Contents/MacOS/MyApp", true),
    ("Contents/MacOS/MyApp.debug.dylib", true),
    ("Frameworks/Features.framework/Features", false),
    ("Frameworks/libFeatures.dylib", false),
    ("Contents/Frameworks/Features.framework/Versions/A/Features", false),
    ("PlugIns/Widget.appex/Widget", false)
  ])
  func isExecutableImage_isTheAppsOwnBinaryOnly(path: String, isExecutable: Bool) {
    #expect(LinkedCodeLogic.isExecutableImage(atRelativePath: path) == isExecutable)
  }

  @Test(arguments: [
    ("MyApp", true),
    ("MyApp.debug.dylib", true),
    ("Frameworks/Features.framework/Features", true),
    ("Frameworks/AppsFlyerLib.framework/AppsFlyerLib", true),
    ("Frameworks/libswift_Concurrency.dylib", false),
    ("Frameworks/SuperwallKit.framework/SuperwallKit", false),
    ("Frameworks/Superscript.framework/Superscript", false)
  ])
  func isThirdPartyImage_skipsSwiftLibrariesAndSuperwall(path: String, isThirdParty: Bool) {
    #expect(LinkedCodeLogic.isThirdPartyImage(atRelativePath: path) == isThirdParty)
  }

  @Test(arguments: [("Tapes Dev", "Tapes_Dev"), ("blank-app", "blank_app"), ("1Up", "_1Up"), ("Kanna", "Kanna")])
  func mainModuleName_isTheExecutableAsAnIdentifier(executable: String, module: String) {
    #expect(LinkedCodeLogic.mainModuleName(executableName: executable) == module)
  }

  // A white-label app can build executables `BrandA` and `BrandB` from one module.
  @Test func mainModuleNames_coverARenamedExecutableProductOrModule() {
    let modules = LinkedCodeLogic.mainModuleNames(
      infoDictionary: [
        "CFBundleExecutable": "Brand A",
        "CFBundleName": "Storefront",
        "NSPrincipalClass": "NSApplication",
        "UIApplicationSceneManifest": [
          "UISceneConfigurations": [
            "UIWindowSceneSessionRoleApplication": [
              [
                "UISceneClassName": "UIWindowScene",
                "UISceneDelegateClassName": "App.SceneDelegate"
              ]
            ]
          ]
        ]
      ]
    )

    #expect(modules == ["Brand_A", "Storefront", "App"])
    #expect(LinkedCodeLogic.mainModuleNames(infoDictionary: [:]).isEmpty)
  }

  /// Where the test bundle's own image is in dyld's list, and its path.
  private func testBundleImage() throws -> (index: UInt32, path: String) {
    let testBinary = try #require(Bundle(for: AppSessionManagerTests.self).executableURL).lastPathComponent
    for index in 0..<_dyld_image_count() {
      guard let name = _dyld_get_image_name(index) else {
        continue
      }
      let path = String(cString: name)
      if path.hasSuffix("/" + testBinary) {
        return (index, path)
      }
    }
    throw CocoaError(.fileNoSuchFile)
  }

  /// The bytes of a `dylib_command`: the command, its size, where the name starts,
  /// a timestamp and two versions, then the name.
  private func dylibCommand(
    _ command: UInt32,
    name: String,
    nameOffset: UInt32 = 24,
    terminated: Bool = true
  ) -> [UInt8] {
    let nameBytes = Array(name.utf8) + (terminated ? [0] : [])
    let fields: [UInt32] = [command, UInt32(24 + nameBytes.count), nameOffset, 0, 0, 0]
    return fields.flatMap { field in
      withUnsafeBytes(of: field.littleEndian) { Array($0) }
    } + nameBytes
  }
}
