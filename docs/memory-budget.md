# Packet Tunnel 内存预算

## 阈值

| `phys_footprint` | 动作 |
| --- | --- |
| 小于 32 MiB | 正常稳态目标 |
| Go soft limit 34 MiB | Go runtime 默认软限制 |
| 40–45 MiB | 清空 Go 日志并执行 GC/`FreeOSMemory` |
| 45–50 MiB | 关闭活动连接、将 Go soft limit 降到 28 MiB，再清理 |
| 达到 50 MiB | 写入脱敏终止摘要并主动停止 Tunnel |

内存监控每秒读取一次 Darwin 进程 `phys_footprint`，同时响应 warning/critical memory-pressure 事件。`runtime.MemStats` 只用于 Go 宿主测试，不能代替 iOS 进程指标。

## 峰值控制

- YAML、Merge、JavaScriptCore、Provider 下载和规范化 JSON 生成都在主 App 进程完成。
- 扩展按文件加载经过摘要校验的 generation，不接触 YAML 对象图。
- Go 配置入口限制为 16 MiB，并通过 `json.Decoder` 读取；移动端补丁在消费后释放原始 proxy/provider/rule 区段。
- Core 只有一个活动实例；重载不允许新旧实例长期并存。
- Go 日志环最多 1000 条，规则/连接/日志查询都分页；代理组快照每组最多 512 个节点。
- PacketFlow 回退每批最多 32 包，socket 缓冲和单帧大小固定，没有按流量增长的共享队列。
- 配置历史、运行 generation 和界面快照均有保留上限。

## 自动化证据及其限制

宿主测试验证阈值映射、内存终止记录结构、清理动作、万条规则加载和清理后日志释放。万条规则测试要求 Go retained heap 增量不超过 32 MiB，用于捕捉明显回归；它不是扩展总 `phys_footprint` 的证明。

模拟器和 Device SDK 无签名构建也不能给出 jetsam 阈值。50 MiB 是本工程主动执行的硬上限，不是对所有 iOS 设备系统限制的声明。

真机仍需分别记录 system/mixed/gVisor 的启动峰值、稳态、重载峰值、高并发 TCP/UDP、QUIC、Wi-Fi/蜂窝切换和长稳曲线。完成前应把任何内存结论描述为“代码预算已落实、真机基线待测”。
