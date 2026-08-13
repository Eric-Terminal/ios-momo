# 构建与签名

## 环境

当前已验证组合：

- macOS 与 Xcode 26
- Apple Swift 6
- Go 1.26.5
- XcodeGen 2.46.0
- iOS 17.0 或更高部署目标

Go 版本必须与 `Core/VERSION` 完全一致。核心脚本会检查版本，避免不同 Go runtime 改变内存和 ABI 行为。

## 本地无签名构建

```sh
./Core/scripts/build-xcframework.sh
xcodegen generate
swift test
./Core/scripts/test-c-abi.sh

xcodebuild -project ClashVergeIOS.xcodeproj \
  -scheme ClashVergeIOS \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build

xcodebuild -project ClashVergeIOS.xcodeproj \
  -scheme ClashVergeIOS \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO build
```

`build-xcframework.sh` 会执行以下固定流程：

1. 从 `Core/VERSION` 读取 tag、commit、Go 版本和 build tags。
2. 从 `https://github.com/MetaCubeX/mihomo.git` 获取上游并校验 origin 与 commit。
3. 顺序应用 `Core/patches/`，拒绝无法由补丁集解释的 Vendor 修改。
4. 分别构建设备 arm64、模拟器 arm64/x86_64 静态归档。
5. 生成被 Git 忽略的 `Frameworks/MihomoCore.xcframework`。

从干净工作区执行完整验收：

```sh
./scripts/verify-local.sh
```

验收脚本还会运行 Go race 测试、生成第三方许可证归档，并确认工作区没有误跟踪本机签名、规划或真机验证文件。

## 本机签名

将本机团队标识写入被忽略的 `Config/Local.xcconfig`：

```xcconfig
DEVELOPMENT_TEAM = 你的团队标识
```

不要把这个文件、描述文件、证书或 App Group 容器内容加入 Git。

工程已声明 App Groups 和 Packet Tunnel entitlements；开发者后台仍需为自己的标识启用相同能力：

1. 打开 Apple Developer 的 [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list)。
2. 建立一个 App Group，并把 `Config/Base.xcconfig` 中的本地 bundle/group 标识替换为你自己的唯一标识。
3. 为主 App ID 和 Packet Tunnel Extension App ID 启用同一个 App Groups capability。
4. 为扩展 App ID 启用 Network Extensions，并使用 `packet-tunnel-provider` entitlement。
5. 能力变更后重新生成 Development provisioning profiles，在 Xcode 的 Signing & Capabilities 中选择同一团队。

Apple 的通用操作说明见 [配置 Network Extension](https://developer.apple.com/documentation/xcode/configuring-network-extensions) 和 [启用 App capability](https://developer.apple.com/help/account/identifiers/enable-app-capabilities/)。若开发者后台不显示 Network Extensions，先确认账号角色、显式 App ID 和 Apple 当前的 capability 支持范围；不要通过删除 entitlement 绕过。

## 真机边界

无签名 Device SDK 构建只能证明 arm64 与 iOS SDK 编译通过，不能证明描述文件、系统 VPN 授权、utun 实现细节或 50 MiB 真机预算。真机操作清单保存在本机忽略文件中，不提交到仓库。完成真机验证前，不把当前状态描述为可发布版本。
