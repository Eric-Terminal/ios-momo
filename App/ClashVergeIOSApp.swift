import SwiftUI

@main
struct ClashVergeIOSApp: App {
    @State private var tunnelController = TunnelController()
    @State private var configurationController = ConfigurationController()
    private let subscriptionRefreshCoordinator = SubscriptionBackgroundRefreshCoordinator()

    init() {
        subscriptionRefreshCoordinator.register()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(tunnelController)
                .environment(configurationController)
                .task {
                    subscriptionRefreshCoordinator.bind(controller: configurationController)
                    configurationController.onRuntimeConfigurationCommitted = { generation in
                        try await tunnelController.reloadConfiguration(generation: generation)
                    }
                    configurationController.onSubscriptionScheduleChanged = {
                        subscriptionRefreshCoordinator.schedule()
                    }
                    async let loadConfigurations: Void = configurationController.load()
                    async let loadTunnel: Void = tunnelController.reload()
                    _ = await (loadConfigurations, loadTunnel)
                    await configurationController.refreshDueSubscriptions()
                    subscriptionRefreshCoordinator.schedule()
                }
        }
    }
}
