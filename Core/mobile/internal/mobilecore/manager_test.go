package mobilecore

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"testing"

	C "github.com/metacubex/mihomo/constant"
)

func TestCreateSnapshotAndDestroy(t *testing.T) {
	configDirectory, configPath := writeTestConfig(t)
	manager := NewManager()
	handle, err := manager.Create(configDirectory, configPath, 128*1_048_576, 100)
	if err != nil {
		t.Fatalf("创建 Core：%v", err)
	}

	snapshotData, err := manager.Snapshot(handle)
	if err != nil {
		t.Fatalf("读取快照：%v", err)
	}
	var snapshot Snapshot
	if err := json.Unmarshal(snapshotData, &snapshot); err != nil {
		t.Fatalf("解析快照：%v", err)
	}
	if snapshot.State != StateCreated || snapshot.Handle != handle {
		t.Fatalf("快照状态不正确：%+v", snapshot)
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(snapshotData, &fields); err != nil {
		t.Fatalf("解析快照字段：%v", err)
	}
	if _, exists := fields["stack"]; exists {
		t.Fatal("尚未启动的 Core 快照不应包含运行协议栈")
	}
	if err := manager.Destroy(handle); err != nil {
		t.Fatalf("销毁 Core：%v", err)
	}
}

func TestOnlyOneInstanceCanExist(t *testing.T) {
	configDirectory, configPath := writeTestConfig(t)
	manager := NewManager()
	handle, err := manager.Create(configDirectory, configPath, 128*1_048_576, 100)
	if err != nil {
		t.Fatalf("创建 Core：%v", err)
	}
	defer manager.Destroy(handle)

	_, err = manager.Create(configDirectory, configPath, 128*1_048_576, 100)
	if !errors.Is(err, ErrBusy) {
		t.Fatalf("期望返回忙碌错误，实际为：%v", err)
	}
}

func TestConfigCannotEscapeContainer(t *testing.T) {
	configDirectory := t.TempDir()
	outsideDirectory := t.TempDir()
	outsidePath := filepath.Join(outsideDirectory, "canonical.json")
	if err := os.WriteFile(outsidePath, []byte(`{}`), 0o600); err != nil {
		t.Fatalf("写入测试配置：%v", err)
	}

	_, _, err := validateConfigPath(configDirectory, outsidePath)
	if !errors.Is(err, ErrInvalidArgument) {
		t.Fatalf("期望拒绝越界路径，实际为：%v", err)
	}
}

func TestCanonicalJSONKeepsClashRules(t *testing.T) {
	_, configPath := writeTestConfig(t)
	parsedConfig, _, err := loadCanonicalConfig(configPath)
	if err != nil {
		t.Fatalf("解析规范 JSON：%v", err)
	}
	if len(parsedConfig.Rules) != 1 {
		t.Fatalf("期望保留一条 Clash 规则，实际为 %d", len(parsedConfig.Rules))
	}
}

func TestMapStack(t *testing.T) {
	for _, testCase := range []struct {
		name  string
		value int32
		stack Stack
		want  C.TUNStack
	}{
		{name: "系统栈", value: 0, stack: StackSystem, want: C.TunSystem},
		{name: "混合栈", value: 1, stack: StackMixed, want: C.TunMixed},
		{name: "gVisor 栈", value: 2, stack: StackGVisor, want: C.TunGvisor},
		{name: "MIPS 栈", value: 3, stack: StackMIPS, want: C.TunMips},
	} {
		t.Run(testCase.name, func(t *testing.T) {
			if int32(testCase.stack) != testCase.value {
				t.Fatalf("协议栈 ABI 值为 %d，期望 %d", testCase.stack, testCase.value)
			}
			stack, err := mapStack(testCase.stack)
			if err != nil || stack != testCase.want {
				t.Fatalf("映射结果为 %v，期望 %v，错误为 %v", stack, testCase.want, err)
			}
		})
	}

	for _, invalid := range []Stack{-1, 4} {
		if _, err := mapStack(invalid); !errors.Is(err, ErrInvalidArgument) {
			t.Fatalf("期望拒绝未知协议栈 %d，实际错误为 %v", invalid, err)
		}
	}
}

func TestCanonicalJSONDecodesMIPSStack(t *testing.T) {
	configPath := filepath.Join(t.TempDir(), "canonical.json")
	data := []byte(`{"rules":["MATCH,DIRECT"],"tun":{"stack":"mips"}}`)
	if err := os.WriteFile(configPath, data, 0o600); err != nil {
		t.Fatalf("写入 MIPS 测试配置：%v", err)
	}
	_, tunConfig, err := loadCanonicalConfig(configPath)
	if err != nil {
		t.Fatalf("解析规范化 JSON：%v", err)
	}
	if tunConfig.Stack != C.TunMips {
		t.Fatalf("TUN 协议栈为 %v，期望 %v", tunConfig.Stack, C.TunMips)
	}
}

func TestCopyJSONMetricsAndRejectUnknownSection(t *testing.T) {
	configDirectory, configPath := writeTestConfig(t)
	manager := NewManager()
	handle, err := manager.Create(configDirectory, configPath, 128*1_048_576, 100)
	if err != nil {
		t.Fatalf("创建 Core：%v", err)
	}
	defer manager.Destroy(handle)

	data, err := manager.CopyJSON(handle, JSONSectionMetrics, 0, 0)
	if err != nil {
		t.Fatalf("读取指标 JSON：%v", err)
	}
	var snapshot Snapshot
	if err := json.Unmarshal(data, &snapshot); err != nil {
		t.Fatalf("解析指标 JSON：%v", err)
	}
	if snapshot.State != StateCreated {
		t.Fatalf("指标状态不正确：%s", snapshot.State)
	}

	_, err = manager.CopyJSON(handle, JSONSection(99), 0, 0)
	if !errors.Is(err, ErrInvalidArgument) {
		t.Fatalf("期望拒绝未知 JSON 区段，实际为：%v", err)
	}
}

func TestRuleProviderSnapshotUsesBoundedMetadata(t *testing.T) {
	data, err := json.Marshal(ruleProvidersSnapshot())
	if err != nil {
		t.Fatalf("编码规则 Provider 快照：%v", err)
	}
	var snapshot struct {
		Providers []RuleProviderSnapshot `json:"providers"`
	}
	if err := json.Unmarshal(data, &snapshot); err != nil {
		t.Fatalf("解析规则 Provider 快照：%v", err)
	}
	if snapshot.Providers == nil {
		t.Fatal("规则 Provider 快照必须返回数组而不是 null")
	}
}

func TestTrimMemoryDropsLogHistory(t *testing.T) {
	configDirectory, configPath := writeTestConfig(t)
	manager := NewManager()
	handle, err := manager.Create(configDirectory, configPath, 128*1_048_576, 100)
	if err != nil {
		t.Fatalf("创建 Core：%v", err)
	}
	defer manager.Destroy(handle)

	manager.instance.stopLogs()
	manager.instance.logs = []LogEntry{{Level: "info", Message: "测试日志"}}
	if err := manager.TrimMemory(handle); err != nil {
		t.Fatalf("清理 Core 内存：%v", err)
	}
	if len(manager.instance.logs) != 0 {
		t.Fatal("内存清理后仍保留日志历史")
	}
}

func TestDelayTestArguments(t *testing.T) {
	for _, testCase := range []struct {
		name    string
		url     string
		timeout int
		valid   bool
	}{
		{name: "HTTPS", url: "https://example.com/generate_204", timeout: 5_000, valid: true},
		{name: "非 HTTP", url: "file:///tmp/probe", timeout: 5_000},
		{name: "缺少主机", url: "https:///probe", timeout: 5_000},
		{name: "超时过短", url: "https://example.com/generate_204", timeout: 100},
	} {
		t.Run(testCase.name, func(t *testing.T) {
			err := validateTestURL(testCase.url, testCase.timeout)
			if testCase.valid && err != nil {
				t.Fatalf("期望测速参数有效，实际为：%v", err)
			}
			if !testCase.valid && !errors.Is(err, ErrInvalidArgument) {
				t.Fatalf("期望拒绝测速参数，实际为：%v", err)
			}
		})
	}
}

func TestLocalFileProvidersLoadInsideRuntimeGeneration(t *testing.T) {
	configDirectory := t.TempDir()
	resourcesDirectory := filepath.Join(configDirectory, "resources")
	if err := os.Mkdir(resourcesDirectory, 0o700); err != nil {
		t.Fatalf("创建 Provider 资源目录：%v", err)
	}
	if err := os.WriteFile(
		filepath.Join(resourcesDirectory, "proxy.yaml"),
		[]byte("proxies: []\n"),
		0o600,
	); err != nil {
		t.Fatalf("写入代理 Provider：%v", err)
	}
	if err := os.WriteFile(
		filepath.Join(resourcesDirectory, "rules.yaml"),
		[]byte("payload:\n  - example.com\n"),
		0o600,
	); err != nil {
		t.Fatalf("写入规则 Provider：%v", err)
	}
	configPath := filepath.Join(configDirectory, "canonical.json")
	configData := []byte(`{
  "mode": "rule",
  "log-level": "silent",
  "proxy-providers": {
    "nodes": {"type":"file","path":"./resources/proxy.yaml"}
  },
  "rule-providers": {
    "privacy": {"type":"file","behavior":"domain","format":"yaml","path":"./resources/rules.yaml"}
  },
  "proxy-groups": [{"name":"节点选择","type":"select","use":["nodes"]}],
  "rules": ["RULE-SET,privacy,DIRECT", "MATCH,DIRECT"],
  "tun": {"enable": false, "stack": "system"}
}`)
	if err := os.WriteFile(configPath, configData, 0o600); err != nil {
		t.Fatalf("写入 Provider 配置：%v", err)
	}

	manager := NewManager()
	handle, err := manager.Create(configDirectory, configPath, 128*1_048_576, 100)
	if err != nil {
		t.Fatalf("加载本地 Provider 配置：%v", err)
	}
	defer manager.Destroy(handle)
	if _, exists := manager.instance.parsedConfig.Providers["nodes"]; !exists {
		t.Fatal("没有加载 generation 内的代理 Provider")
	}
	if _, exists := manager.instance.parsedConfig.RuleProviders["privacy"]; !exists {
		t.Fatal("没有加载 generation 内的规则 Provider")
	}
}

func TestRepresentativeCompatibilityFixture(t *testing.T) {
	fixturePath := repositoryFixturePath(t, "representative.json")
	parsedConfig, tunConfig, err := loadCanonicalConfig(fixturePath)
	if err != nil {
		t.Fatalf("解析人工兼容语料：%v", err)
	}
	for _, proxyName := range []string{
		"人工-SS",
		"人工-VMess",
		"人工-VLESS",
		"人工-Trojan",
		"人工-Hysteria2",
		"人工-TUIC",
		"人工-SSR",
		"节点选择",
	} {
		if _, exists := parsedConfig.Proxies[proxyName]; !exists {
			t.Fatalf("兼容语料没有构造代理或组 %s", proxyName)
		}
	}
	if len(parsedConfig.Rules) != 2 {
		t.Fatalf("规则顺序解析不完整：%d", len(parsedConfig.Rules))
	}
	if tunConfig.Stack != C.TunSystem || tunConfig.MTU != 9000 {
		t.Fatalf("TUN 配置不正确：%+v", tunConfig)
	}
}

func TestTenThousandRulesHaveBoundedRetainedHeap(t *testing.T) {
	rules := make([]string, 0, 10_000)
	for index := range 9_999 {
		rules = append(rules, fmt.Sprintf("DOMAIN,rule-%05d.example.invalid,DIRECT", index))
	}
	rules = append(rules, "MATCH,DIRECT")
	config := map[string]any{
		"mode":         "rule",
		"log-level":    "silent",
		"proxies":      []any{},
		"proxy-groups": []any{},
		"rules":        rules,
		"tun":          map[string]any{"enable": false, "stack": "system"},
	}
	configData, err := json.Marshal(config)
	if err != nil {
		t.Fatalf("编码大规则配置：%v", err)
	}
	configDirectory := t.TempDir()
	configPath := filepath.Join(configDirectory, "canonical.json")
	if err := os.WriteFile(configPath, configData, 0o600); err != nil {
		t.Fatalf("写入大规则配置：%v", err)
	}

	runtime.GC()
	var before runtime.MemStats
	runtime.ReadMemStats(&before)
	manager := NewManager()
	handle, err := manager.Create(configDirectory, configPath, 128*1_048_576, 100)
	if err != nil {
		t.Fatalf("加载大规则配置：%v", err)
	}
	defer manager.Destroy(handle)
	if len(manager.instance.parsedConfig.Rules) != 10_000 {
		t.Fatalf("大规则配置缺失：%d", len(manager.instance.parsedConfig.Rules))
	}
	var after runtime.MemStats
	runtime.ReadMemStats(&after)
	if after.HeapAlloc > before.HeapAlloc+32*1_048_576 {
		t.Fatalf(
			"10k 规则保留堆增长超过 32 MiB：前=%d 后=%d",
			before.HeapAlloc,
			after.HeapAlloc,
		)
	}
}

func repositoryFixturePath(t *testing.T, name string) string {
	t.Helper()
	_, sourceFile, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("无法定位测试源文件")
	}
	return filepath.Clean(filepath.Join(
		filepath.Dir(sourceFile),
		"../../../../Tests/CompatibilityFixtures",
		name,
	))
}

func writeTestConfig(t *testing.T) (string, string) {
	t.Helper()
	configDirectory := t.TempDir()
	configPath := filepath.Join(configDirectory, "canonical.json")
	configData := []byte(`{
  "mode": "rule",
  "log-level": "silent",
  "proxies": [],
  "proxy-groups": [],
  "rules": ["MATCH,DIRECT"],
  "tun": {"enable": false, "stack": "system"}
}`)
	if err := os.WriteFile(configPath, configData, 0o600); err != nil {
		t.Fatalf("写入测试配置：%v", err)
	}
	return configDirectory, configPath
}
