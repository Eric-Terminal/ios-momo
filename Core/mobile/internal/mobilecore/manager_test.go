package mobilecore

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"testing"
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
