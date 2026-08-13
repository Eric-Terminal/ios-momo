import SwiftUI

@main
struct ClashVergeIOSApp: App {
    @State private var tunnelController = TunnelController()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(tunnelController)
                .task {
                    await tunnelController.reload()
                }
        }
    }
}
