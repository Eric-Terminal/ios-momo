import AppCore
import Foundation
import Testing

@Test("主进程把 TUN 路由编译为扩展专用小配置")
func compileTunnelNetworkSettings() throws {
    let json = Data(#"""
    {
      "ipv6": true,
      "dns": {"enable":true,"fake-ip-range":"198.19.0.1/16"},
      "tun": {
        "mtu": 1500,
        "inet6-address": ["fd00::1/126"],
        "route-address": ["10.0.0.0/8", "2001:db8::/32"],
        "route-exclude-address": ["10.1.0.0/16"]
      }
    }
    """#.utf8)

    let configuration = try TunnelNetworkConfigurationCompiler.compile(canonicalJSON: json)

    #expect(configuration.mtu == 1_500)
    #expect(configuration.ipv4Address == "198.19.0.1")
    #expect(configuration.ipv4SubnetMask == "255.255.255.252")
    #expect(configuration.dnsServers == ["198.19.0.2"])
    #expect(configuration.includedIPv4Routes.map(\.destination) == ["10.0.0.0"])
    #expect(configuration.includedIPv6Routes.map(\.destination) == ["2001:db8::"])
    #expect(configuration.excludedIPv4Routes.map(\.prefixLength) == [16])
}

@Test("关闭 IPv6 时不会向 Network Extension 安装 IPv6 路由")
func disableIPv6NetworkSettings() throws {
    let json = Data(#"{"ipv6":false,"dns":{},"tun":{}}"#.utf8)

    let configuration = try TunnelNetworkConfigurationCompiler.compile(canonicalJSON: json)

    #expect(configuration.ipv6Address == nil)
    #expect(configuration.includedIPv6Routes.isEmpty)
    #expect(configuration.includedIPv4Routes.first?.prefixLength == 0)
    #expect(configuration.dnsServers.isEmpty)
}

@Test("无法映射到 iOS 路由表的规则集路由会被明确拒绝")
func rejectRouteAddressSet() {
    let json = Data(#"{"tun":{"route-address-set":["private"]}}"#.utf8)

    #expect(throws: TunnelNetworkConfigurationCompilerError.routeSetUnsupported) {
        try TunnelNetworkConfigurationCompiler.compile(canonicalJSON: json)
    }
}
