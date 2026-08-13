import Foundation
import RuntimeCore

public enum TunnelNetworkConfigurationCompiler {
    public static func compile(canonicalJSON: Data) throws -> TunnelNetworkConfiguration {
        guard let root = try JSONSerialization.jsonObject(with: canonicalJSON) as? [String: Any] else {
            throw TunnelNetworkConfigurationCompilerError.rootMustBeMapping
        }
        let tun = root["tun"] as? [String: Any] ?? [:]
        let dns = root["dns"] as? [String: Any] ?? [:]
        let unsupportedRouteSets = stringArray(tun["route-address-set"])
            + stringArray(tun["route-exclude-address-set"])
        guard unsupportedRouteSets.isEmpty else {
            throw TunnelNetworkConfigurationCompilerError.routeSetUnsupported
        }

        let configuredMTU = tun["mtu"] as? Int ?? 0
        let mtu = configuredMTU == 0 ? 9_000 : configuredMTU
        guard 1_280 ... 9_000 ~= mtu else {
            throw TunnelNetworkConfigurationCompilerError.invalidMTU(mtu)
        }

        let configuredFakeIPRange = dns["fake-ip-range"] as? String
        let fakeIPRange = configuredFakeIPRange.flatMap { $0.isEmpty ? nil : $0 }
            ?? "198.18.0.1/16"
        let fakeIPRoute = try IPNetwork.route(
            fakeIPRange
        )
        guard IPNetwork.isIPv4(fakeIPRoute.destination) else {
            throw TunnelNetworkConfigurationCompilerError.invalidFakeIPRange
        }
        let ipv4Address = fakeIPRoute.destination
        let dnsAddress = try IPNetwork.nextIPv4Address(after: ipv4Address)

        let ipv6Enabled = root["ipv6"] as? Bool == true
        let requestedIPv6 = (tun["inet6-address"] as? [String])?.first
            ?? "fdfe:dcba:9876::1/126"
        let ipv6Route = ipv6Enabled ? try IPNetwork.route(requestedIPv6) : nil
        if let ipv6Route, !IPNetwork.isIPv6(ipv6Route.destination) {
            throw TunnelNetworkConfigurationCompilerError.invalidIPv6Address
        }

        let includedRoutes = stringArray(tun["route-address"])
            + stringArray(tun["inet4-route-address"])
            + stringArray(tun["inet6-route-address"])
        let excludedRoutes = stringArray(tun["route-exclude-address"])
            + stringArray(tun["inet4-route-exclude-address"])
            + stringArray(tun["inet6-route-exclude-address"])
        let parsedIncluded = try includedRoutes.isEmpty
            ? [IPNetwork.route("0.0.0.0/0"), IPNetwork.route("::/0")]
            : includedRoutes.map(IPNetwork.route)
        let parsedExcluded = try excludedRoutes.map(IPNetwork.route)

        return TunnelNetworkConfiguration(
            mtu: mtu,
            ipv4Address: ipv4Address,
            ipv4SubnetMask: try IPNetwork.ipv4SubnetMask(prefixLength: 30),
            ipv6Address: ipv6Route?.destination,
            ipv6PrefixLength: ipv6Route?.prefixLength,
            dnsServers: dns["enable"] as? Bool == true ? [dnsAddress] : [],
            includedIPv4Routes: parsedIncluded.filter { IPNetwork.isIPv4($0.destination) },
            excludedIPv4Routes: parsedExcluded.filter { IPNetwork.isIPv4($0.destination) },
            includedIPv6Routes: ipv6Enabled
                ? parsedIncluded.filter { IPNetwork.isIPv6($0.destination) }
                : [],
            excludedIPv6Routes: ipv6Enabled
                ? parsedExcluded.filter { IPNetwork.isIPv6($0.destination) }
                : []
        )
    }

    private static func stringArray(_ value: Any?) -> [String] {
        value as? [String] ?? []
    }
}

public enum TunnelNetworkConfigurationCompilerError: LocalizedError, Equatable {
    case invalidFakeIPRange
    case invalidIPv6Address
    case invalidMTU(Int)
    case routeSetUnsupported
    case rootMustBeMapping

    public var errorDescription: String? {
        switch self {
        case .invalidFakeIPRange: "dns.fake-ip-range 必须是 IPv4 CIDR。"
        case .invalidIPv6Address: "tun.inet6-address 必须是 IPv6 CIDR。"
        case let .invalidMTU(value): "TUN MTU 必须处于 1280–9000，当前为 \(value)。"
        case .routeSetUnsupported:
            "iOS 系统路由暂不支持 tun.route-address-set 或 route-exclude-address-set，请改用 CIDR 数组。"
        case .rootMustBeMapping: "运行配置的根节点必须是映射。"
        }
    }
}
