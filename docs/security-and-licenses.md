# 安全、隐私与许可证边界

## 源码与分支

本项目源码按 GPL-3.0-only 发布：

- `Alpha` 是持续开发分支。
- `Meta` 是通过完整本地验收的稳定快照。
- 源码提交不得包含真实订阅、节点凭据、签名证书、Team ID 或 App Group 容器内容。
- `Config/Local.xcconfig`、`Vendor/`、`Artifacts/`、生成的 XCFramework、`PLAN.md` 和真机验证清单始终保持未跟踪。
- 当前仓库只发布源码，不发布 IPA、TestFlight、Ad Hoc 包或其他二进制制品。

公开源码不会匿名化贡献者。Git 提交作者、GPG 签名、GitHub 账户以及公开分支都属于可观察元数据；分支布局不能被当作身份保护或法律保护。

## 许可证现状

当前固定的 mihomo `v1.19.34`（`0455d0d28c4526937380505153e65a843d8612e8`）仓库根许可证是 GNU GPL v3。本项目公开源代码时保留许可证、补丁与固定来源，二进制分发须满足对应源码和许可证告知等义务。参见 [GNU GPL FAQ](https://www.gnu.org/licenses/gpl-faq.html) 与固定 tag 的 [LICENSE](https://github.com/MetaCubeX/mihomo/blob/v1.19.34/LICENSE)。

本工程把 mihomo 静态链接进 iOS XCFramework。Apple 平台分发条款、签名/DRM 与 GPLv3 的组合影响需要独立法律审查；公开源码不自动意味着可以把同一组合提交 App Store。

本次升级引入了 `mips` 协议栈使用的 `mipstack`。许可证归档应按移动端实际链接的依赖重新核对，包括 `mipstack`，并确认 `no_easytier` 已排除 EasyTier 的 WASM 实现。

Yams 6.2.2 和其使用的 libYAML 采用 MIT 许可证。精确版本与第三方许可证副本由 `Core/scripts/archive-licenses.sh` 生成到已忽略的 `Artifacts/ThirdPartyLicenses/`。

`THIRD_PARTY_NOTICES.md` 是工程清单，不是法律意见，也不是完整的二进制发布合规包。

## App Store 与实现风险

当前有两处只适合研究与源码协作、提交 App Store 前必须重新设计或正式评估的非公开实现依赖：

- 为优先直连 utun，代码通过 KVC 读取 `NEPacketTunnelFlow` 的 `socket.fileDescriptor`；失败时会回退到公开 PacketFlow API，但 KVC 路径本身存在系统版本和审核风险。
- JavaScript 脚本时限调用 `JSContextGroupSetExecutionTimeLimit` SPI，避免无限循环拖死主 App；该符号不是公开 JavaScriptCore API。

另外，Network Extension entitlement 能否签发由 Apple 账号和 App ID 状态决定。无签名编译通过不代表具备发布资格。

## 敏感数据

订阅 URL 使用仅本设备可迁移策略的 Keychain 项保存；YAML、Provider 和运行包位于 App Group。真实配置往往包含服务器、UUID、密码、证书或订阅 token：

- 不要把真实配置放进测试语料、Issue、提交历史或构建日志。
- 报告问题时应从人工兼容语料构造最小复现，不上传原始订阅。
- 导出日志虽然会做规则化脱敏，仍应在发送前人工检查。
- 项目不上传遥测，也不自动云备份这些数据。
