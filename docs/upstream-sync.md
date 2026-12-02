# mihomo 上游同步

## 固定来源

`Core/VERSION` 是唯一版本来源，当前固定：

- 仓库：`https://github.com/MetaCubeX/mihomo.git`
- Tag `v1.19.34`
- Commit `0455d0d28c4526937380505153e65a843d8612e8`
- Go：`1.26.5`
- 构建标签 `with_low_memory,with_gvisor,no_tailscale,no_fake_tcp,no_easytier`

`v1.19.34` 支持 `mips`，实现来自 `mipstack`。移动端启用 `no_easytier`，将使用 Go 堆外 WASM 内存的 EasyTier 实现排除在 iOS 产物之外。`go mod tidy` 会读取不同构建标签下的源码，因此模块元数据仍记录 EasyTier 依赖。

`Core/scripts/prepare-upstream.sh` 校验 origin 和 commit，再依次应用：

1. `0001-sing-tun-own-file-descriptor.patch`：明确 sing-tun 注入 fd 的所有权。
2. `0002-config-json-rules-tag.patch`：允许规范化 JSON 规则进入 mihomo 配置模型。
3. `0003-config-release-consumed-raw-sections.patch`：配置解析后尽早释放移动端不再需要的原始区段。

脚本对已有改动的 Vendor 工作树逐一检查补丁能否反向应用。验收升级时应将应用补丁后的完整差异与三个补丁的预期结果比对。

上游默认分支不参与版本判断，也不会在首次准备源码时被检出。检查稳定更新只读取语义版本 tag：

```sh
./Core/scripts/check-upstream.sh
```

脚本同时验证当前 tag 仍指向 `Core/VERSION` 中固定的 commit，防止上游移动 tag 后构建内容在不知情时改变。预发布 tag 会被忽略；`Alpha` 分支只用于人工提前观察兼容性，不作为可发布构建输入。

## 升级操作

升级必须作为一次独立、可回滚的本地提交完成：

1. 运行更新检查器，阅读目标 tag 的发行说明、Go 版本、`go.mod` 和许可证原文，并比较当前 tag 到目标 tag 的提交。
2. 更新 `Core/VERSION`，在干净 Vendor 上重放现有补丁；冲突必须形成可审查的新补丁，不能直接改 Vendor。
3. 检查 C ABI 头文件和导出符号没有意外变化。
4. 运行 `go test`、race 测试、Swift 测试、C ABI smoke、XCFramework 和两个 iOS SDK 无签名构建。
5. 用人工兼容语料验证 Swift 规范化 JSON 与新 core 一致。
6. 重新生成 `Artifacts/ThirdPartyLicenses`，比较依赖与许可证差异。
7. 真机分别验证 `system`、`mips`、`mixed` 和 `gvisor` 的启动、重载、TCP/UDP/IPv6、网络切换与内存曲线，并核对扩展实际运行的栈。此次升级的真机验证待执行。

不要追踪每日 Alpha，也不要因为当前 mihomo 主分支使用了不同许可证，就推断历史 tag 的许可证已经改变。每次固定版本都必须以该 tag 内的许可证原文为准。
