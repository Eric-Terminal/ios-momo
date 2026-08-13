# 私密开发、隐私与许可证边界

## 仓库边界

本项目当前只允许保存在本机 Git 仓库中：

- 不添加 Git remote，不 push，不创建 GitHub/GitLab 仓库。
- 不发布源码、安装包、TestFlight、Ad Hoc 包或可下载制品。
- 不向第三方发送包含本项目代码的 Issue、PR、压缩包或日志。
- `Config/Local.xcconfig`、`Vendor/`、`Artifacts/`、生成的 XCFramework、`PLAN.md` 和真机验证清单必须保持未跟踪。
- 提交前只暂存明确文件，并检查 diff、remote 和忽略项。

这是一项工程操作边界，不是对任何司法辖区风险的判断。涉及当地法律、雇佣/学校政策、出口管制或向他人提供软件时，应让有资质的专业人士结合事实判断。

## 许可证现状

当前固定的 mihomo `v1.19.29` 仓库根许可证是 GNU GPL v3。GNU 的 GPL FAQ 区分了组织/个人内部私下修改和向外分发；一旦向他人提供包含 GPL 代码的程序，源代码提供、许可证告知、对应源码和组合程序许可等义务可能被触发。参见 [GNU GPL FAQ](https://www.gnu.org/licenses/gpl-faq.html) 与固定 tag 的 [LICENSE](https://github.com/MetaCubeX/mihomo/blob/v1.19.29/LICENSE)。

本工程把 mihomo 静态链接进 iOS XCFramework。Apple 平台分发条款、签名/DRM 与 GPLv3 的组合影响需要独立法律审查，不能仅凭“自己写了 UI”或“仓库不公开”作出可分发结论。因此，任何源码或二进制分发都是停止线；在完成审查并满足相应义务前不得执行。

Yams 6.2.2 和其使用的 libYAML 采用 MIT 许可证。精确版本与第三方许可证副本由 `Core/scripts/archive-licenses.sh` 生成到已忽略的 `Artifacts/ThirdPartyLicenses/`。本仓库根目录没有为自有代码授予公开许可；这也不能覆盖或取消第三方许可证义务。

`THIRD_PARTY_NOTICES.md` 是工程清单，不是法律意见，也不是完整的发布合规包。

## App Store 与实现风险

当前有两处只适合本地研究、分发前必须重新设计或正式评估的非公开实现依赖：

- 为优先直连 utun，代码通过 KVC 读取 `NEPacketTunnelFlow` 的 `socket.fileDescriptor`；失败时会回退到公开 PacketFlow API，但 KVC 路径本身存在系统版本和审核风险。
- JavaScript 脚本时限调用 `JSContextGroupSetExecutionTimeLimit` SPI，避免无限循环拖死主 App；该符号不是公开 JavaScriptCore API。

另外，Network Extension entitlement 能否签发由 Apple 账号和 App ID 状态决定。无签名编译通过不代表具备发布资格。

## 敏感数据

订阅 URL 使用仅本设备可迁移策略的 Keychain 项保存；YAML、Provider 和运行包位于 App Group。真实配置往往包含服务器、UUID、密码、证书或订阅 token：

- 不要把真实配置放进测试语料、提交历史或构建日志。
- 导出日志虽然会做规则化脱敏，仍应在发送前人工检查。
- 删除 App 或清理 App Group/Keychain 前先确认是否需要保留自己的配置；本项目不上传遥测或云备份这些数据。
