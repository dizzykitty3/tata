import SwiftUI

@main
struct TATAApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .modifier(SystemQuickInfoFormatObserver())
        }
    }
}
