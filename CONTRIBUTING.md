# 贡献指南

## 开发分支

功能和修复以 `Alpha` 为目标分支；`Meta` 只接收完成完整验收后的稳定快照。提交应保持单一职责，并使用 Conventional Commits 格式。

## 本地验证

修改 Swift、Go Core、C ABI、配置编译或 Xcode 工程后，至少运行：

```sh
./scripts/verify-local.sh
```

若修改会影响真实 TUN、Network Extension entitlement、网络切换或内存预算，还应在具备权限的真机上执行对应验证，但不得把设备标识、Team ID、真实订阅或诊断原文提交到仓库。

## 测试语料

所有代理、域名、密码、UUID 和证书必须人工构造。域名优先使用 `.example.invalid`，不要把脱敏后的真实订阅当作测试样本。

## Issue 与安全问题

普通缺陷可以提交最小复现和脱敏日志。可能泄露凭据、绕过内存边界或影响用户流量安全的问题，不应先公开披露；请使用仓库的私密漏洞报告入口。
