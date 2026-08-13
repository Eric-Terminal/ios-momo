import Foundation

public enum ProxyStack: String, CaseIterable, Codable, Identifiable, Sendable {
    case system
    case mixed
    case gvisor

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .system: "System"
        case .mixed: "Mixed"
        case .gvisor: "gVisor"
        }
    }

    public var riskDescription: String {
        switch self {
        case .system:
            "默认栈优先使用系统网络能力，内存占用最低。"
        case .mixed:
            "UDP 会进入用户态协议栈，高并发时可能明显增加扩展内存。"
        case .gvisor:
            "完整用户态协议栈占用最高，复杂配置可能触及 50 MiB 硬上限。"
        }
    }
}
