# Clash Verge iOS

一个仅供本地私有开发的原生 SwiftUI + Network Extension iOS Clash/Mihomo 客户端。主 App 负责 YAML、Merge、JavaScript 和远程 Provider 预处理，Packet Tunnel Extension 只加载规范化运行包，并以 50 MiB 作为设计硬上限。

> 当前仓库不得创建远程、推送、公开或向第三方分发源码与安装包。固定的 mihomo `v1.19.29` 使用 GPL-3.0；分发前必须先完成独立的许可证与法律审查。详见 [私密开发与许可证](docs/private-development.md)。

## 构成

- `App/`：SwiftUI 主 App、配置管理和 `NETunnelProviderManager` 控制面。
- `PacketTunnel/`：独立的 Packet Tunnel Extension、TUN 数据面和内存监控。
- `Packages/AppCore/`：YAML/Merge/JavaScript 编译、订阅、Provider 本地化。
- `Packages/RuntimeCore/`：版本化运行包、网络配置和代理栈模型。
- `Packages/TunnelCore/`：内存预算、PacketFlow 帧、网络切换与消息协议。
- `Packages/MihomoKit/`：Swift 对 mihomo C ABI 的生命周期包装。
- `Core/`：固定上游版本、移动端补丁、Go 桥接与 XCFramework 构建脚本。
- `Tests/`：Swift、Go、C ABI 与人工兼容语料测试。

整体边界见 [架构说明](docs/architecture.md)，配置覆盖范围见 [配置兼容性](docs/configuration-compatibility.md)。

## 从干净工作区构建

当前固定工具版本为 Xcode 26、Swift 6、Go 1.26.5 与 XcodeGen。首次构建会从官方仓库获取固定的 mihomo commit，并把生成物写入已忽略的 `Vendor/`、`Core/mobile/build/` 和 `Frameworks/`。

```sh
./Core/scripts/build-xcframework.sh
xcodegen generate
swift test

xcodebuild -project ClashVergeIOS.xcodeproj \
  -scheme ClashVergeIOS \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

完整的本地无签名验收可直接运行：

```sh
./scripts/verify-local.sh
```

该脚本会拒绝存在 Git 远程的工作区，并依次验证 Go、Swift、C ABI、XCFramework、模拟器与 iOS Device SDK 无签名构建，以及第三方许可证归档。具体环境与签名配置见 [构建说明](docs/building.md)。

## 当前验证边界

自动化测试能够验证配置编译、运行包事务、FFI 生命周期、内存策略、TUN fd 校验、PacketFlow 帧、消息协议和网络切换状态机。它不能替代真机上的 VPN 授权、真实 `phys_footprint`、蜂窝/Wi-Fi 切换和长时间稳定性验证；这些工作保留在本机忽略的验证清单中，不进入 Git。
