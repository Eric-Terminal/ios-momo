import Foundation

public enum ProxyStack: String, CaseIterable, Codable, Identifiable, Sendable {
    case system
    case mips
    case mixed
    case gvisor

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .system: "System"
        case .mips: "MIPS"
        case .mixed: "Mixed"
        case .gvisor: "gVisor"
        }
    }

    public var hasHighMemoryRisk: Bool {
        switch self {
        case .system, .mips: false
        case .mixed, .gvisor: true
        }
    }

    public var riskDescription: String {
        switch self {
        case .system:
            "通过系统网络栈转发 TCP 流量，内存占用最低，适合日常连接与规则分流。"
        case .mips:
            "Mihomo 内置的轻量用户态 IP 协议栈，兼顾连接兼容性与低内存开销。"
        case .mixed:
            "TCP 走系统栈、UDP 交由 gVisor 处理；高并发 UDP 下扩展内存可能逼近 50 MiB 硬上限。"
        case .gvisor:
            "流量全部由 gVisor 在用户态处理，内存占用最高，易触及 50 MiB 硬上限，仅建议排查兼容问题时使用。"
        }
    }
}
