import SwiftUI

struct RootView: View {
    var body: some View {
        TabView {
            NavigationStack {
                OverviewView()
            }
            .tabItem {
                Label("首页", systemImage: "bolt.horizontal.circle")
            }

            NavigationStack {
                ConfigurationView()
            }
            .tabItem {
                Label("配置", systemImage: "doc.text")
            }

            NavigationStack {
                SettingsView()
            }
            .tabItem {
                Label("设置", systemImage: "gearshape")
            }
        }
    }
}
