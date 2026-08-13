import Testing
import TunnelCore

@Test("网络状态机只在断网和恢复边界产生动作")
func networkTransitionEdges() {
    var transition = TunnelNetworkTransition()

    #expect(transition.observe(isAvailable: true) == .none)
    #expect(transition.observe(isAvailable: true) == .none)
    #expect(transition.observe(isAvailable: false) == .markReasserting)
    #expect(transition.observe(isAvailable: false) == .none)
    #expect(transition.observe(isAvailable: true) == .restoreNetworkSettings)
    #expect(transition.observe(isAvailable: true) == .none)
}

@Test("可用网络从 Wi-Fi 切换到蜂窝时会重装路由")
func availableInterfaceChange() {
    var transition = TunnelNetworkTransition()

    #expect(transition.observe(isAvailable: true, pathIdentifier: "wifi:en0") == .none)
    #expect(transition.observe(isAvailable: true, pathIdentifier: "wifi:en0") == .none)
    #expect(
        transition.observe(isAvailable: true, pathIdentifier: "cellular:pdp_ip0")
            == .restoreNetworkSettings
    )
}

@Test("启动时已经断网会立即进入恢复状态")
func initiallyUnavailableNetwork() {
    var transition = TunnelNetworkTransition()

    #expect(transition.observe(isAvailable: false) == .markReasserting)
    #expect(transition.observe(isAvailable: true) == .restoreNetworkSettings)
}
