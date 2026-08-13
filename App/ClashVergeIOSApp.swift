import SwiftUI

@main
struct ClashVergeIOSApp: App {
    @State private var tunnelController = TunnelController()
    @State private var configurationController = ConfigurationController()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(tunnelController)
                .environment(configurationController)
                .task {
                    async let loadConfigurations: Void = configurationController.load()
                    async let loadTunnel: Void = tunnelController.reload()
                    _ = await (loadConfigurations, loadTunnel)
                }
        }
    }
}
