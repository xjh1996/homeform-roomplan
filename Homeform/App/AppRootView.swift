import SwiftUI

struct AppRootView: View {
    var body: some View {
        TabView {
            DashboardView().tabItem { Label("概览", systemImage: "square.grid.2x2") }
            NavigationStack { ProjectsView() }.tabItem { Label("空间模型", systemImage: "cube.transparent") }
        }
        .tint(HomeStyle.deepGreen)
    }
}
