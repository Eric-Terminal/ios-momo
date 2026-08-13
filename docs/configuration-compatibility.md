# 配置兼容性

## 编译顺序

主 App 对配置执行固定顺序：

1. 读取最多 10 MiB 的源 YAML，并要求根节点是字符串键映射。
2. 统一顶层键大小写。
3. 按用户顺序执行 Merge 深合并；每份增强最多 1 MiB。
4. 按用户顺序运行 JavaScript `main(config, profileName)`；每份脚本最多 1 MiB、最长 5 秒、最多 1000 条或 1 MiB 日志。
5. 规范化 mihomo JSON 边界，例如把 Sniffer 数字端口转为字符串。
6. 下载 HTTP(S) `proxy-providers` 与 `rule-providers`，写入 generation 的 `resources/`，再把配置改写为相对 `file` Provider。
7. 编译 iOS 路由、DNS、MTU 与 TUN 设置，生成 schema v2 运行包。

Tunnel Extension 只读取规范化 JSON 和本地 Provider 文件，不重新解析 YAML，也不在扩展里联网下载 Provider。

## 已覆盖语料

`Tests/CompatibilityFixtures/representative.yaml` 是不含真实凭据的人工配置，当前自动化覆盖：

- Shadowsocks、VMess、VLESS、Trojan、Hysteria2、TUIC、SSR。
- `select` 代理组与节点顺序。
- Rule 模式和规则顺序。
- IPv6、fake-ip DNS、Sniffer 与 TUN system 栈。
- 相同规范化 JSON 被 Go Core 的真实 mihomo `config.UnmarshalRawConfig` 接受。

这是一组代表性语料，不等同于 mihomo 全字段兼容承诺。新增或升级协议字段时，应先补人工 YAML/JSON 语料，再升级固定 core。

## Provider 约束

- 只本地化类型为 `http` 且 URL scheme 为 HTTP/HTTPS 的 Provider。
- 单个 Provider 最大 32 MiB，总计最大 128 MiB。
- 请求超时为 30 秒，必须获得 2xx 响应。
- 资源名由 section、Provider 名和 URL 的 SHA-256 前缀生成，配置中不保留远程 URL 与刷新间隔。
- Core 快照只保留 Provider 名、类型、行为和条目数，不复制规则正文。

## 明确限制

- 源配置和最终规范化配置最大 10 MiB；Core 入口另有 16 MiB 防线。
- `tun.route-address-set` 与 `tun.route-exclude-address-set` 暂不映射到 `NEPacketTunnelNetworkSettings`，会明确拒绝；应使用 CIDR 地址数组。
- JavaScript 兼容的是 Clash Verge 风格的 `main(config, profileName)` 与有限 `console`，不是 Node.js 环境，没有文件系统、网络、模块加载器或浏览器 DOM。
- 脚本超时使用 JavaScriptCore 的 `JSContextGroupSetExecutionTimeLimit` SPI。它只存在于主 App，但仍是非公开接口；面向 App Store 分发前必须替换或通过正式审核评估。
- `system` 是低内存默认栈；`mixed` 与 `gvisor` 依赖带 `with_gvisor` 的 core 构建，不能保证在复杂配置下低于 50 MiB。
- 自动化测试不覆盖真实代理服务器互通、运营商网络、QUIC 长稳或所有 mihomo 配置字段。
