import SwiftUI

struct RootView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage("app-appearance") private var appearance = AppAppearance.system.rawValue
    @State private var selectedSection: AppSection? = .overview

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                NavigationSplitView {
                    List(AppSection.allCases, selection: $selectedSection) { section in
                        Label(section.title, systemImage: section.symbol)
                            .tag(section)
                    }
                    .navigationTitle("Clash Verge")
                } detail: {
                    NavigationStack {
                        destination(for: selectedSection ?? .overview)
                    }
                }
            } else {
                TabView(selection: $selectedSection) {
                    ForEach(AppSection.allCases) { section in
                        NavigationStack {
                            destination(for: section)
                        }
                        .tabItem {
                            Label(section.title, systemImage: section.symbol)
                        }
                        .tag(section as AppSection?)
                    }
                }
            }
        }
        .preferredColorScheme(AppAppearance(rawValue: appearance)?.colorScheme)
    }

    @ViewBuilder
    private func destination(for section: AppSection) -> some View {
        switch section {
        case .overview: OverviewView()
        case .configurations: ConfigurationView()
        case .proxies: ProxyGroupsView()
        case .connections: ConnectionsView()
        case .rules: RulesView()
        case .logs: LogsView()
        case .inspection: TrafficInspectionView()
        case .rewrite: TrafficRewriteGroupsView()
        case .settings: SettingsView()
        }
    }
}
