import Darwin
import Foundation

public struct TunnelNetworkRoute: Codable, Equatable, Sendable {
    public let destination: String
    public let prefixLength: Int

    public init(destination: String, prefixLength: Int) {
        self.destination = destination
        self.prefixLength = prefixLength
    }
}

public struct TunnelNetworkConfiguration: Codable, Equatable, Sendable {
    public let mtu: Int
    public let ipv4Address: String
    public let ipv4SubnetMask: String
    public let ipv6Address: String?
    public let ipv6PrefixLength: Int?
    public let dnsServers: [String]
    public let includedIPv4Routes: [TunnelNetworkRoute]
    public let excludedIPv4Routes: [TunnelNetworkRoute]
    public let includedIPv6Routes: [TunnelNetworkRoute]
    public let excludedIPv6Routes: [TunnelNetworkRoute]

    public init(
        mtu: Int,
        ipv4Address: String,
        ipv4SubnetMask: String,
        ipv6Address: String?,
        ipv6PrefixLength: Int?,
        dnsServers: [String],
        includedIPv4Routes: [TunnelNetworkRoute],
        excludedIPv4Routes: [TunnelNetworkRoute],
        includedIPv6Routes: [TunnelNetworkRoute],
        excludedIPv6Routes: [TunnelNetworkRoute]
    ) {
        self.mtu = mtu
        self.ipv4Address = ipv4Address
        self.ipv4SubnetMask = ipv4SubnetMask
        self.ipv6Address = ipv6Address
        self.ipv6PrefixLength = ipv6PrefixLength
        self.dnsServers = dnsServers
        self.includedIPv4Routes = includedIPv4Routes
        self.excludedIPv4Routes = excludedIPv4Routes
        self.includedIPv6Routes = includedIPv6Routes
        self.excludedIPv6Routes = excludedIPv6Routes
    }
}

public enum IPNetwork {
    public static func route(_ value: String) throws -> TunnelNetworkRoute {
        let components = value.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2,
              let prefixLength = Int(components[1])
        else {
            throw IPNetworkError.invalidCIDR(value)
        }
        let address = String(components[0])
        if isIPv4(address) {
            guard 0 ... 32 ~= prefixLength else { throw IPNetworkError.invalidCIDR(value) }
        } else if isIPv6(address) {
            guard 0 ... 128 ~= prefixLength else { throw IPNetworkError.invalidCIDR(value) }
        } else {
            throw IPNetworkError.invalidCIDR(value)
        }
        return TunnelNetworkRoute(destination: address, prefixLength: prefixLength)
    }

    public static func ipv4SubnetMask(prefixLength: Int) throws -> String {
        guard 0 ... 32 ~= prefixLength else {
            throw IPNetworkError.invalidPrefixLength(prefixLength)
        }
        let mask = prefixLength == 0 ? UInt32(0) : UInt32.max << (32 - prefixLength)
        return [24, 16, 8, 0].map { String((mask >> $0) & 0xff) }.joined(separator: ".")
    }

    public static func nextIPv4Address(after address: String) throws -> String {
        var binary = in_addr()
        guard inet_pton(AF_INET, address, &binary) == 1 else {
            throw IPNetworkError.invalidAddress(address)
        }
        let hostValue = UInt32(bigEndian: binary.s_addr)
        guard hostValue < UInt32.max else { throw IPNetworkError.invalidAddress(address) }
        let next = hostValue + 1
        return [24, 16, 8, 0].map { String((next >> $0) & 0xff) }.joined(separator: ".")
    }

    public static func isIPv4(_ address: String) -> Bool {
        var binary = in_addr()
        return inet_pton(AF_INET, address, &binary) == 1
    }

    public static func isIPv6(_ address: String) -> Bool {
        var binary = in6_addr()
        return inet_pton(AF_INET6, address, &binary) == 1
    }
}

public enum IPNetworkError: LocalizedError, Equatable {
    case invalidAddress(String)
    case invalidCIDR(String)
    case invalidPrefixLength(Int)

    public var errorDescription: String? {
        switch self {
        case let .invalidAddress(value): "无效的 IP 地址：\(value)"
        case let .invalidCIDR(value): "无效的 CIDR：\(value)"
        case let .invalidPrefixLength(value): "无效的 IPv4 前缀长度：\(value)"
        }
    }
}
