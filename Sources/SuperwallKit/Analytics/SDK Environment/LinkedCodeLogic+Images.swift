//
//  LinkedCodeLogic+Images.swift
//  SuperwallKit
//
//  Created by Jake Mor on 23/10/2026.
//

import Foundation
import MachO
import ObjectiveC

// MARK: - Class names

extension LinkedCodeLogic {
  /// An image inside the app bundle that was loaded when the names were read.
  struct LoadedImage: Equatable {
    /// Where it is in the app bundle, such as `Frameworks/Mixpanel.framework/Mixpanel`.
    let relativePath: String
    var classNames: [String] = []
    /// The install names of the libraries it links, such as
    /// `@rpath/Mixpanel.framework/Mixpanel`.
    var linkedLibraries: [String] = []
  }

  /// The runtime names of the classes in the images inside `bundleURL`.
  ///
  /// That's the main executable, in a debug build the `<App>.debug.dylib` that holds
  /// the app's code, and the embedded frameworks, which can hold SDKs too: CocoaPods
  /// builds each pod as one, and an app split into its own frameworks can link SDKs
  /// into them. See ``isThirdPartyImage(atRelativePath:)`` for what's skipped, and
  /// ``classNames(in:)`` for how the names are sorted.
  ///
  /// `objc_copyClassNamesForImage` reads the names without realizing the classes,
  /// unlike `objc_getClassList`. Swift classes that don't inherit from `NSObject`
  /// aren't Objective-C runtime classes, so a module made only of those isn't seen.
  static func appClassNames(bundleURL: URL) -> AppClassNames {
    let bundlePrefixes = pathPrefixes(of: bundleURL)

    var images: [LoadedImage] = []
    for index in 0..<_dyld_image_count() {
      guard let imageName = _dyld_get_image_name(index) else {
        continue
      }
      // Only a string compare per image: most images are in the shared cache,
      // and resolving every path would touch the disk hundreds of times.
      let imagePath = String(cString: imageName)
      guard
        let path = relativePath(of: imagePath, in: bundlePrefixes),
        isThirdPartyImage(atRelativePath: path)
      else {
        continue
      }
      // An app can unload a library on another thread at any time. Holding the
      // image open keeps it in memory while it's read.
      guard let handle = dlopen(imagePath, RTLD_NOLOAD) else {
        continue
      }
      defer { dlclose(handle) }
      var image = LoadedImage(
        relativePath: path,
        linkedLibraries: linkedLibraries(ofImageAt: index, path: imagePath)
      )
      // Each call scans the loaded images for this one by path. That's about half
      // a millisecond natively, but tens of milliseconds in the Simulator.
      var count: UInt32 = 0
      if let classNames = objc_copyClassNamesForImage(imagePath, &count) {
        image.classNames = (0..<Int(count)).map { String(cString: classNames[$0]) }
        free(classNames)
      }
      images.append(image)
    }
    return classNames(in: images)
  }

  /// Sorts the images' class names by whether the image is loaded before the app
  /// runs: the executable is, and so is every image one of those links.
  static func classNames(in images: [LoadedImage]) -> AppClassNames {
    var indexesByKey: [String: [Int]] = [:]
    for (index, image) in images.enumerated() {
      indexesByKey[imageKey(ofPath: image.relativePath), default: []].append(index)
    }

    var linkedAtLaunch = Set(
      images.indices.filter { isExecutableImage(atRelativePath: images[$0].relativePath) }
    )
    var unvisited = Array(linkedAtLaunch)
    while let index = unvisited.popLast() {
      let linked = images[index].linkedLibraries.flatMap { indexesByKey[imageKey(ofPath: $0)] ?? [] }
      for linkedIndex in linked where !linkedAtLaunch.contains(linkedIndex) {
        linkedAtLaunch.insert(linkedIndex)
        unvisited.append(linkedIndex)
      }
    }

    var names = AppClassNames()
    for (index, image) in images.enumerated() {
      if linkedAtLaunch.contains(index) {
        names.linkedAtLaunch += image.classNames
      } else {
        names.loadedLater += image.classNames
      }
    }
    return names
  }

  /// What an image's path and the install name that links it have in common: the
  /// framework's directory and binary (`Mixpanel.framework/Mixpanel`), or the file
  /// name of a dylib that isn't in a framework.
  ///
  /// A Mac framework keeps its binary in `Versions/A`, which an install name can
  /// leave out, so that part isn't compared.
  static func imageKey(ofPath path: String) -> String {
    let components = path.split(separator: "/")
    guard let file = components.last else {
      return path
    }
    guard let framework = components.dropLast().last(where: { $0.hasSuffix(".framework") }) else {
      return String(file)
    }
    return "\(framework)/\(file)"
  }

  /// The load commands that make dyld load another library along with an image:
  /// `LC_LOAD_DYLIB`, `LC_LOAD_WEAK_DYLIB`, `LC_REEXPORT_DYLIB` and
  /// `LC_LOAD_UPWARD_DYLIB`. Swift doesn't import the last three.
  private static let linkingLoadCommands: Set<UInt32> = [0xc, 0x8000_0018, 0x8000_001f, 0x8000_0023]

  /// The install names of the libraries inside the app that the loaded image at
  /// `index` links, read from its header.
  ///
  /// Only names relative to the app, such as `@rpath/Mixpanel.framework/Mixpanel`:
  /// the system's libraries are linked by their full path.
  ///
  /// The caller holds the image at `path` open. A library unloaded since `index`
  /// was read moves every later image down the list, so the header is only read
  /// if it's still the one for `path`.
  static func linkedLibraries(ofImageAt index: UInt32, path: String) -> [String] {
    var info = Dl_info()
    guard
      let header = _dyld_get_image_header(index),
      dladdr(header, &info) != 0,
      info.dli_fbase == UnsafeMutableRawPointer(mutating: header),
      let name = info.dli_fname,
      String(cString: name) == path
    else {
      return []
    }
    let headerSize: Int
    switch header.pointee.magic {
    case MH_MAGIC_64:
      headerSize = MemoryLayout<mach_header_64>.size
    case MH_MAGIC:
      // watchOS on arm64_32.
      headerSize = MemoryLayout<mach_header>.size
    default:
      return []
    }

    var libraries: [String] = []
    var command = UnsafeRawPointer(header).advanced(by: headerSize)
    let end = command.advanced(by: Int(header.pointee.sizeofcmds))
    for _ in 0..<header.pointee.ncmds {
      guard command.advanced(by: MemoryLayout<load_command>.size) <= end else {
        break
      }
      let size = Int(command.loadUnaligned(as: load_command.self).cmdsize)
      guard
        size >= MemoryLayout<load_command>.size,
        command.advanced(by: size) <= end
      else {
        break
      }
      if let library = linkedLibrary(inLoadCommand: UnsafeRawBufferPointer(start: command, count: size)),
        library.hasPrefix("@") {
        libraries.append(library)
      }
      command = command.advanced(by: size)
    }
    return libraries
  }

  /// The install name in a load command that links a library, or `nil` for any
  /// other command.
  static func linkedLibrary(inLoadCommand command: UnsafeRawBufferPointer) -> String? {
    guard
      command.count >= MemoryLayout<dylib_command>.size,
      linkingLoadCommands.contains(command.loadUnaligned(as: load_command.self).cmd)
    else {
      return nil
    }
    let nameOffset = Int(command.loadUnaligned(as: dylib_command.self).dylib.name.offset)
    guard nameOffset < command.count else {
      return nil
    }
    // The name runs to the first zero byte, and never past the command.
    let name = command[nameOffset...].prefix { $0 != 0 }
    return String(bytes: name, encoding: .utf8)
  }

  /// Whether the image at `path`, relative to the app bundle, is the app's
  /// executable or the `<App>.debug.dylib` beside it: at the top of the bundle on
  /// iOS, and in `Contents/MacOS` on a Mac.
  static func isExecutableImage(atRelativePath path: String) -> Bool {
    let components = path.split(separator: "/")
    return components.count == 1
      || (components.count == 3 && components.starts(with: ["Contents", "MacOS"]))
  }

  /// Whether to read the classes of the image at `path`, relative to the app bundle.
  ///
  /// Skips the Swift back-deployment `libswift*` dylibs Apple embeds, and
  /// SuperwallKit's own frameworks when they're embedded.
  static func isThirdPartyImage(atRelativePath path: String) -> Bool {
    let components = path.split(separator: "/")
    if let file = components.last,
      file.hasPrefix("libswift") {
      return false
    }
    return !components.contains { component in
      component.hasSuffix(".framework")
        && superwallModules.contains(String(component.dropLast(".framework".count)))
    }
  }

  /// The bundle's path, and the same path with and without `/private`, since dyld
  /// and `Bundle` can disagree on it.
  private static func pathPrefixes(of url: URL) -> [String] {
    let path = url.path
    let resolved = url.resolvingSymlinksInPath().path
    return Array(Set([path, resolved, "/private" + resolved])).map { $0 + "/" }
  }

  private static func relativePath(of path: String, in prefixes: [String]) -> String? {
    guard let prefix = prefixes.first(where: { path.hasPrefix($0) }) else {
      return nil
    }
    return String(path.dropFirst(prefix.count))
  }
}
