import NetworkExtension

final class PacketTunnelProvider: NEPacketTunnelProvider {
    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        // 空壳扩展不能伪装成可用代理；在内核接入前明确拒绝启动，避免系统流量被黑洞吞掉。
        completionHandler(PacketTunnelStartupError.coreNotLinked)
    }

    override func stopTunnel(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}

private enum PacketTunnelStartupError: LocalizedError {
    case coreNotLinked

    var errorDescription: String? {
        "mihomo-mobile 尚未装载，Packet Tunnel 已拒绝接管流量。"
    }
}
