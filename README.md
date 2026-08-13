# Clash Verge iOS

一个本地私有开发的原生 SwiftUI + Network Extension iOS Clash/Mihomo 客户端。项目把 YAML、Merge 与 JavaScript 配置处理留在主 App，把 Packet Tunnel Extension 控制在 50 MiB 内，并通过可追踪上游的 mihomo-mobile 薄 fork 保持 Clash 配置兼容。

## 当前工程结构

- `App/`：SwiftUI 主 App 与 `NETunnelProviderManager` 管理。
- `PacketTunnel/`：独立的 Packet Tunnel Extension。
- `Packages/AppCore/`：配置模型与 App Group 运行包事务。
- `Packages/TunnelCore/`：扩展生命周期、TUN 与内存预算。
- `Packages/MihomoKit/`：Swift 到 mihomo C ABI 的所有权边界。
- `Core/`：固定上游版本、移动端补丁与 XCFramework 构建脚本。
- `Tests/`：不依赖真机的单元和宿主集成测试。

## 本地构建

需要 Xcode 26、Swift 6、Go 1.26 与 XcodeGen。

```sh
xcodegen generate
swift test
xcodebuild -project ClashVergeIOS.xcodeproj \
  -scheme ClashVergeIOS \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

本机签名配置写入被忽略的 `Config/Local.xcconfig`：

```xcconfig
DEVELOPMENT_TEAM = 你的团队标识
```

运行 VPN 还需要为 App ID 配置 App Groups 与 Network Extensions。真机安装、授权和内存验证在代码与自动化测试完成后单独执行。
