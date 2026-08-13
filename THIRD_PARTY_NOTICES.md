# 第三方软件说明

本文件仅记录当前本地构建使用的主要第三方软件，不构成法律意见，也不授予本项目自有代码的公开使用许可。

## mihomo

- 来源：<https://github.com/MetaCubeX/mihomo>
- 固定版本：`v1.19.29`
- 固定 commit：`e26714a181ac0e2fa803453c0a8e9a9ce94e31cb`
- 许可证：GNU General Public License v3.0
- 原文：<https://github.com/MetaCubeX/mihomo/blob/v1.19.29/LICENSE>

本地构建会重放 `Core/patches/` 中的移动端修改，并把 core 静态打入 XCFramework。源码发布遵守 GPL-3.0；二进制分发还需要独立审查 Apple 平台条款与完整的许可证履行方式。

## Yams 与 libYAML

- 来源：<https://github.com/jpsim/Yams>
- 固定版本：`6.2.2`
- 许可证：MIT

## 完整构建依赖归档

执行以下命令，把固定 mihomo、Yams 和当前 Go 依赖中可定位的 `LICENSE`、`COPYING`、`NOTICE` 文件归档到 Git 忽略目录：

```sh
./Core/scripts/archive-licenses.sh
```

生成的 `Artifacts/ThirdPartyLicenses/INDEX.md` 会记录模块、版本和实际找到的文件。每次更新依赖都必须重新生成并人工检查；脚本未找到许可证文本的依赖不能被视为自动完成了合规审查。
