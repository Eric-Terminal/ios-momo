import SwiftUI

@main
struct ClashVergeIOSApp: App {
    @State private var tunnelController = TunnelController()
    @State private var configurationController = ConfigurationController()
    @State private var trafficInspectionController = TrafficInspectionController()
    private let subscriptionRefreshCoordinator = SubscriptionBackgroundRefreshCoordinator()

    init() {
        subscriptionRefreshCoordinator.register()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(tunnelController)
                .environment(configurationController)
                .environment(trafficInspectionController)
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
                    async let loadInspection: Void = trafficInspectionController.load()
                    _ = await (loadConfigurations, loadTunnel, loadInspection)
                    await configurationController.refreshDueSubscriptions()
                    subscriptionRefreshCoordinator.schedule()
                }
        }
    }
}
