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
                ProxyGroupsView()
            }
            .tabItem {
                Label("代理", systemImage: "point.3.connected.trianglepath.dotted")
            }

            NavigationStack {
                ConnectionsView()
            }
            .tabItem {
                Label("连接", systemImage: "network")
            }

            NavigationStack {
                RulesView()
            }
            .tabItem {
                Label("规则", systemImage: "list.bullet.rectangle")
            }

            NavigationStack {
                LogsView()
            }
            .tabItem {
                Label("日志", systemImage: "text.alignleft")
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
