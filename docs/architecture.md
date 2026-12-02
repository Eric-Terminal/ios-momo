# 架构说明

## 进程边界

```text
SwiftUI 主 App
  ├─ 导入、下载和保存 Clash YAML
  ├─ Yams 解析、Merge 深合并、JavaScriptCore 脚本
  ├─ 远程 Provider 下载并改写为本地文件
  ├─ 路由、DNS 与 TUN 参数预编译
  └─ App Group 中原子提交运行 generation
                 │
                 │ manifest + 小型版本化控制消息
                 ▼
Packet Tunnel Extension（50 MiB 设计硬上限）
  ├─ NetworkExtension 生命周期与网络设置
  ├─ utun fd 定位，失败时启用 PacketFlow 桥
  ├─ 分级内存压力收敛与诊断
  └─ MihomoCore 稳定 C ABI
                 │
                 ▼
mihomo v1.19.34（Go）
  ├─ Clash 代理、代理组、规则和 DNS 语义
  ├─ system / mips / mixed / gvisor TUN 栈
  └─ 运行协议栈、连接、流量、规则、Provider 与日志快照
```

主 App 和 Packet Tunnel Extension 是两个独立进程。YAML 对象图、JavaScriptCore 上下文和 Provider 下载数据只在主 App 存活，扩展不读取原始 YAML，也不在启动参数里复制大配置。

## 运行包事务

主 App 将规范化 JSON 和本地 Provider 资源写入 App Group 的新 generation。每个文件记录大小与 SHA-256；目录完整写入并同步后，才原子替换 `current` 指针。扩展在加载前检查 schema、generation、路径、大小和摘要。

配置重载先验证目标 generation。若新配置启动失败，控制面重新激活上一个已验证 generation，避免把半份配置留给扩展。历史运行包有界保留，不形成无上限缓存。

## C ABI 与 Go Core

Swift 只持有整数 handle，不持有 Go 对象。创建、启动、重载、停止、销毁、代理选择、连接关闭、快照和内存清理均通过 `MihomoCore.h` 的窄接口完成：

- Core 生命周期由 actor 串行化；停止和销毁可重复调用。
- Go panic 在 ABI 边界转换为错误码与错误缓冲。
- 返回数据由调用方提供有界缓冲或显式复制，不跨边界悬挂 Go 指针。
- 运行配置最大 16 MiB，采用流式 JSON 解码；已消费的原始配置区段会尽快释放。
- `debug.SetMemoryLimit` 在实例创建时生效，默认 34 MiB。

移动端差异以 `Core/patches/` 中三个可重放补丁维护，协议实现来自官方 mihomo commit `0455d0d28c4526937380505153e65a843d8612e8`。构建标签记录在 `Core/VERSION`，其中 `no_easytier` 排除 EasyTier 的 WASM 实现。

## TUN 数据面

优先路径在应用 `NEPacketTunnelNetworkSettings` 后定位当前 utun socket，验证接口类型并把 `dup` 后的 fd 交给 sing-tun。Core 只拥有并关闭副本，NetworkExtension 保留原始 fd 的所有权。

若 fd 无法唯一且安全地定位，则使用公开的 `NEPacketTunnelFlow` API。兼容桥使用 socketpair、有界 socket 缓冲和每批最多 32 个数据包的批处理，不逐包调用 Go FFI，也没有无界队列。当前证据不足以证明共享内存环形缓冲区值得增加的复杂度，因此没有引入。

直接路径读取 `packetFlow` 的 `socket.fileDescriptor` 实现细节并辅以 fd 扫描校验，不属于稳定的公开 API 契约。这是本地工程可以接受、但分发或提交 App Store 前必须重新评估的兼容性与审核风险；公开 PacketFlow 回退不依赖这条路径。

## 栈与网络恢复

`system` 是默认栈。`mips` 由纯 Go 的 `mipstack` 实现，不依赖内核回环路由。`mixed` 和 `gvisor` 在高并发或复杂配置下有更高的内存风险，四种栈的升级后真机基线待测。

用户选择的栈通过版本化启动请求传入 C ABI。Core 在 TUN 启动成功后把实际运行的栈写入指标快照，App 通过扩展控制消息读取。热重载沿用已启动的 TUN 协议栈，切换协议栈需要重新连接。

扩展监听 `NWPathMonitor`。网络不可用时进入 reasserting；同一路径恢复时请求 Core 重连，接口发生变化时执行受控重载。启动、停止和重载都通过单一生命周期入口收敛，避免多个 Core 并存。

## 数据与隐私

订阅 URL 存入 Keychain，保护级别为 `AfterFirstUnlockThisDeviceOnly`。配置 YAML、历史 revision、Provider 资源、运行包和内存终止摘要位于 App Group 容器；其中配置与资源仍可能包含凭据，不应导出或纳入 Git。日志导出前会脱敏 URL、用户名密码、IP 和域名，但不应把自动脱敏视为可以公开真实配置的保证。
