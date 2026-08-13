import Darwin
import Foundation

public struct PacketFlowFrame: Equatable, Sendable {
    public static let headerLength = 4

    public let packet: Data
    public let protocolFamily: sa_family_t

    public init(packet: Data, protocolFamily: sa_family_t) throws {
        guard !packet.isEmpty else {
            throw PacketFlowFrameError.emptyPacket
        }
        guard protocolFamily == sa_family_t(AF_INET) || protocolFamily == sa_family_t(AF_INET6) else {
            throw PacketFlowFrameError.unsupportedProtocolFamily(protocolFamily)
        }
        self.packet = packet
        self.protocolFamily = protocolFamily
    }

    public init(datagram: Data) throws {
        guard datagram.count > Self.headerLength else {
            throw PacketFlowFrameError.truncatedDatagram
        }
        let family = datagram.prefix(Self.headerLength).reduce(UInt32(0)) {
            ($0 << 8) | UInt32($1)
        }
        guard family <= UInt32(sa_family_t.max) else {
            throw PacketFlowFrameError.unsupportedProtocolFamily(sa_family_t.max)
        }
        try self.init(
            packet: datagram.dropFirst(Self.headerLength),
            protocolFamily: sa_family_t(family)
        )
    }

    public func encodedDatagram() -> Data {
        var family = UInt32(protocolFamily).bigEndian
        var result = Data(bytes: &family, count: Self.headerLength)
        result.append(packet)
        return result
    }
}

public enum PacketFlowFrameError: LocalizedError, Equatable {
    case emptyPacket
    case truncatedDatagram
    case unsupportedProtocolFamily(sa_family_t)

    public var errorDescription: String? {
        switch self {
        case .emptyPacket:
            "PacketFlow 返回了空 IP 包。"
        case .truncatedDatagram:
            "PacketFlow 桥接数据报缺少完整的协议族头或 IP 包。"
        case let .unsupportedProtocolFamily(family):
            "PacketFlow 桥接不支持协议族：\(family)"
        }
    }
}
