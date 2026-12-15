import SuperwallKit
import SwiftUI

@main
struct SizeAnalysisApp: App {
  init() {
    Superwall.configure(apiKey: "size-analysis")
  }

  var body: some Scene {
    WindowGroup {
      EmptyView()
    }
  }
}
