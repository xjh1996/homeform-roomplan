import SwiftUI

@main
struct HomeformApp: App {
    @StateObject private var store = ProjectStore()

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environmentObject(store)
                .preferredColorScheme(.light)
        }
    }
}
