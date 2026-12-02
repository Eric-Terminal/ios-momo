package mobilecore

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/component/memory"
	"github.com/metacubex/mihomo/component/process"
	"github.com/metacubex/mihomo/component/profile/cachefile"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	LC "github.com/metacubex/mihomo/listener/config"
	singtun "github.com/metacubex/mihomo/listener/sing_tun"
	mlog "github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/tunnel/statistic"
	"golang.org/x/sys/unix"
	"local/iosclash/mobile/internal/inspection"
)

const (
	DefaultMemoryLimitBytes int64 = 34 * 1_048_576
	DefaultGCPercent              = 50
	maximumConfigBytes      int64 = 16 * 1_048_576
)

type State string

const (
	StateCreated State = "created"
	StateRunning State = "running"
	StateStopped State = "stopped"
)

type Stack int32

const (
	StackSystem Stack = iota
	StackMixed
	StackGVisor
	StackMIPS
)

type TunnelMode int32

const (
	TunnelModeGlobal TunnelMode = iota
	TunnelModeRule
	TunnelModeDirect
)

type DataPath int32

const (
	DataPathDirectUTUN DataPath = iota
	DataPathPacketFlow
)

type JSONSection int32

const (
	JSONSectionMetrics JSONSection = iota
	JSONSectionProxies
	JSONSectionConnections
	JSONSectionRules
	JSONSectionLogs
	JSONSectionRuleProviders
	JSONSectionInspectionSessions
	JSONSectionInspectionStatus
)

type Snapshot struct {
	Handle            uint64 `json:"handle"`
	State             State  `json:"state"`
	Stack             string `json:"stack,omitempty"`
	MihomoVersion     string `json:"mihomoVersion"`
	GoVersion         string `json:"goVersion"`
	MemoryLimitBytes  int64  `json:"memoryLimitBytes"`
	HeapAllocBytes    uint64 `json:"heapAllocBytes"`
	HeapSysBytes      uint64 `json:"heapSysBytes"`
	StackInUseBytes   uint64 `json:"stackInUseBytes"`
	RSSBytes          uint64 `json:"rssBytes"`
	NextGCBytes       uint64 `json:"nextGCBytes"`
	NumGC             uint32 `json:"numGC"`
	Goroutines        int    `json:"goroutines"`
	ActiveConnections int    `json:"activeConnections"`
	UploadTotal       int64  `json:"uploadTotal"`
	DownloadTotal     int64  `json:"downloadTotal"`
	Mode              string `json:"mode"`
}

type instance struct {
	handle              uint64
	state               State
	runningStack        string
	parsedConfig        *config.Config
	tunConfig           LC.Tun
	tunListener         *singtun.Listener
	configApplied       bool
	memoryLimitBytes    int64
	previousMemoryLimit int64
	previousGCPercent   int
	previousMaxProcs    int
	logMutex            sync.Mutex
	logs                []LogEntry
	stopLogCollector    func()
	inspector           *inspection.Engine
}

type ProxyNodeSnapshot struct {
	Name  string `json:"name"`
	Type  string `json:"type"`
	Alive bool   `json:"alive"`
	Delay uint16 `json:"delay"`
}

type ProxyGroupSnapshot struct {
	Name       string              `json:"name"`
	Type       string              `json:"type"`
	Now        string              `json:"now"`
	Selectable bool                `json:"selectable"`
	Hidden     bool                `json:"hidden"`
	Icon       string              `json:"icon,omitempty"`
	Nodes      []ProxyNodeSnapshot `json:"nodes"`
	Truncated  bool                `json:"truncated"`
}

type ConnectionSnapshot struct {
	ID            string   `json:"id"`
	Network       string   `json:"network"`
	Source        string   `json:"source"`
	Destination   string   `json:"destination"`
	Host          string   `json:"host,omitempty"`
	Process       string   `json:"process,omitempty"`
	UploadBytes   int64    `json:"uploadBytes"`
	DownloadBytes int64    `json:"downloadBytes"`
	StartedAt     string   `json:"startedAt"`
	Chains        []string `json:"chains"`
	Rule          string   `json:"rule,omitempty"`
	RulePayload   string   `json:"rulePayload,omitempty"`
}

type RuleSnapshot struct {
	Index    int    `json:"index"`
	Type     string `json:"type"`
	Payload  string `json:"payload"`
	Outbound string `json:"outbound"`
}

type LogEntry struct {
	Timestamp string `json:"timestamp"`
	Level     string `json:"level"`
	Message   string `json:"message"`
}

type RuleProviderSnapshot struct {
	Name        string `json:"name"`
	VehicleType string `json:"vehicleType"`
	Behavior    string `json:"behavior"`
	Count       int    `json:"count"`
}

type Manager struct {
	mutex      sync.Mutex
	nextHandle uint64
	instance   *instance
}

func NewManager() *Manager {
	return &Manager{nextHandle: 1}
}

var DefaultManager = NewManager()

func (m *Manager) Create(
	configDirectory string,
	configPath string,
	memoryLimitBytes int64,
	gcPercent int,
) (uint64, error) {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	if m.instance != nil {
		return 0, ErrBusy
	}
	resolvedDirectory, resolvedConfig, err := validateConfigPath(configDirectory, configPath)
	if err != nil {
		return 0, err
	}
	if memoryLimitBytes == 0 {
		memoryLimitBytes = DefaultMemoryLimitBytes
	}
	if memoryLimitBytes < 16*1_048_576 || memoryLimitBytes > 128*1_048_576 {
		return 0, fmt.Errorf("%w：Go 内存软限制必须处于 16–128 MiB", ErrInvalidArgument)
	}
	if gcPercent == 0 {
		gcPercent = DefaultGCPercent
	}
	if gcPercent < 10 || gcPercent > 200 {
		return 0, fmt.Errorf("%w：GOGC 必须处于 10–200", ErrInvalidArgument)
	}

	previousMemoryLimit := debug.SetMemoryLimit(memoryLimitBytes)
	previousGCPercent := debug.SetGCPercent(gcPercent)
	previousMaxProcs := runtime.GOMAXPROCS(2)
	restoreRuntime := true
	defer func() {
		if restoreRuntime {
			debug.SetMemoryLimit(previousMemoryLimit)
			debug.SetGCPercent(previousGCPercent)
			runtime.GOMAXPROCS(previousMaxProcs)
		}
	}()

	C.SetHomeDir(resolvedDirectory)
	parsedConfig, tunConfig, err := loadCanonicalConfig(resolvedConfig)
	if err != nil {
		return 0, fmt.Errorf("%w：%v", ErrConfig, err)
	}

	handle := m.nextHandle
	m.nextHandle++
	current := &instance{
		handle:              handle,
		state:               StateCreated,
		parsedConfig:        parsedConfig,
		tunConfig:           tunConfig,
		memoryLimitBytes:    memoryLimitBytes,
		previousMemoryLimit: previousMemoryLimit,
		previousGCPercent:   previousGCPercent,
		previousMaxProcs:    previousMaxProcs,
	}
	current.startLogCollector()
	m.instance = current
	restoreRuntime = false
	return handle, nil
}

func (m *Manager) Start(
	handle uint64,
	tunnelFileDescriptor int,
	stack Stack,
	dataPath DataPath,
	mtu uint32,
) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	current, err := m.requireInstance(handle)
	if err != nil {
		return err
	}
	if current.state != StateCreated {
		return fmt.Errorf("%w：当前状态为 %s", ErrInvalidState, current.state)
	}
	if tunnelFileDescriptor < 0 {
		return fmt.Errorf("%w：TUN fd 小于 0", ErrInvalidArgument)
	}
	tunStack, err := mapStack(stack)
	if err != nil {
		return err
	}
	if mtu == 0 {
		mtu = 9000
	}
	if dataPath != DataPathDirectUTUN && dataPath != DataPathPacketFlow {
		return fmt.Errorf("%w：未知 TUN 数据路径 %d", ErrInvalidArgument, dataPath)
	}

	if !current.configApplied {
		executor.ApplyConfig(current.parsedConfig, true)
		current.parsedConfig = nil
		current.configApplied = true
	}

	ownedFileDescriptor, err := unix.Dup(tunnelFileDescriptor)
	if err != nil {
		return fmt.Errorf("复制 TUN fd：%w", err)
	}
	tunConfig := current.tunConfig
	tunConfig.Enable = true
	tunConfig.Stack = tunStack
	tunConfig.MTU = mtu
	tunConfig.FileDescriptor = ownedFileDescriptor
	if dataPath == DataPathPacketFlow {
		// PacketFlow 桥使用 AF_UNIX 数据报，不支持 Darwin utun 专用的 recvmsg_x/sendmsg_x 选项。
		tunConfig.RecvMsgX = false
		tunConfig.SendMsgX = false
	}
	// iOS 的路由和接口生命周期由 Network Extension 管理，Core 只消费已经建立的 utun。
	tunConfig.AutoRoute = false
	tunConfig.AutoRedirect = false
	tunConfig.AutoDetectInterface = false

	coreTunnel := C.Tunnel(tunnel.Tunnel)
	if current.inspector != nil && current.inspector.Enabled() {
		coreTunnel = current.inspector
	}
	tunListener, err := singtun.New(tunConfig, coreTunnel)
	if err != nil {
		return fmt.Errorf("启动 TUN：%w", err)
	}
	current.tunListener = tunListener
	current.runningStack = strings.ToLower(tunStack.String())
	current.state = StateRunning
	debug.FreeOSMemory()
	return nil
}

func (m *Manager) ConfigureInspection(handle uint64, data []byte) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()
	current, err := m.requireInstance(handle)
	if err != nil {
		return err
	}
	if current.state != StateCreated {
		return fmt.Errorf("%w：HTTPS 解密配置只能在 TUN 启动前设置", ErrInvalidState)
	}
	inspector, err := inspection.New(data, tunnel.Tunnel)
	if err != nil {
		return fmt.Errorf("%w：%v", ErrConfig, err)
	}
	current.inspector = inspector
	return nil
}

func (m *Manager) SetInspectionPressure(handle uint64, level inspection.PressureLevel) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()
	current, err := m.requireInstance(handle)
	if err != nil {
		return err
	}
	if current.inspector != nil {
		current.inspector.SetPressure(level)
	}
	return nil
}

func (m *Manager) ClearInspectionSessions(handle uint64) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()
	current, err := m.requireInstance(handle)
	if err != nil {
		return err
	}
	if current.inspector == nil {
		return nil
	}
	return current.inspector.ClearSessions()
}

func (m *Manager) Reload(handle uint64, configDirectory string, configPath string) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	current, err := m.requireInstance(handle)
	if err != nil {
		return err
	}
	if current.state == StateStopped {
		return fmt.Errorf("%w：已停止的实例不能重载", ErrInvalidState)
	}
	resolvedDirectory, resolvedConfig, err := validateConfigPath(configDirectory, configPath)
	if err != nil {
		return err
	}
	C.SetHomeDir(resolvedDirectory)
	parsedConfig, tunConfig, err := loadCanonicalConfig(resolvedConfig)
	if err != nil {
		return fmt.Errorf("%w：%v", ErrConfig, err)
	}

	if current.state == StateRunning {
		// TUN fd 与栈属于本次 Network Extension 生命周期；热重载只替换规则、节点和 DNS。
		executor.ApplyConfig(parsedConfig, false)
		current.parsedConfig = nil
		current.configApplied = true
	} else {
		current.parsedConfig = parsedConfig
		current.configApplied = false
	}
	current.tunConfig = tunConfig
	debug.FreeOSMemory()
	return nil
}

func (m *Manager) Stop(handle uint64) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	current, err := m.requireInstance(handle)
	if err != nil {
		return err
	}
	if current.state == StateStopped {
		return nil
	}

	var closeError error
	if current.tunListener != nil {
		closeError = current.tunListener.Close()
		current.tunListener = nil
	}
	closeAllConnections()
	if current.configApplied {
		executor.Shutdown()
	}
	current.parsedConfig = nil
	current.runningStack = ""
	current.state = StateStopped
	debug.FreeOSMemory()
	return closeError
}

func (m *Manager) Destroy(handle uint64) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	current, err := m.requireInstance(handle)
	if err != nil {
		return err
	}
	if current.tunListener != nil {
		_ = current.tunListener.Close()
		current.tunListener = nil
	}
	current.runningStack = ""
	closeAllConnections()
	if current.configApplied && current.state != StateStopped {
		executor.Shutdown()
	}
	current.stopLogs()
	debug.SetMemoryLimit(current.previousMemoryLimit)
	debug.SetGCPercent(current.previousGCPercent)
	runtime.GOMAXPROCS(current.previousMaxProcs)
	m.instance = nil
	return nil
}

func (m *Manager) SelectProxy(handle uint64, groupName string, proxyName string) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	current, err := m.requireRunning(handle)
	if err != nil {
		return err
	}
	_ = current
	proxy, exists := tunnel.Proxies()[groupName]
	if !exists {
		return fmt.Errorf("%w：代理组 %s", ErrNotFound, groupName)
	}
	selector, selectable := proxy.Adapter().(outboundgroup.SelectAble)
	if !selectable {
		return fmt.Errorf("%w：%s 不是可选择代理组", ErrInvalidArgument, groupName)
	}
	if err := selector.Set(proxyName); err != nil {
		return err
	}
	cachefile.Cache().SetSelected(groupName, proxyName)
	return nil
}

func (m *Manager) TestProxy(
	handle uint64,
	groupName string,
	proxyName string,
	testURL string,
	timeoutMilliseconds int,
) (uint16, error) {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	if _, err := m.requireRunning(handle); err != nil {
		return 0, err
	}
	group, err := findProxyGroup(groupName)
	if err != nil {
		return 0, err
	}
	for _, proxy := range group.Proxies() {
		if proxy.Name() == proxyName {
			return testProxyURL(proxy, testURL, timeoutMilliseconds)
		}
	}
	return 0, fmt.Errorf("%w：代理组 %s 中没有节点 %s", ErrNotFound, groupName, proxyName)
}

func (m *Manager) TestProxyGroup(
	handle uint64,
	groupName string,
	testURL string,
	timeoutMilliseconds int,
) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	if _, err := m.requireRunning(handle); err != nil {
		return err
	}
	group, err := findProxyGroup(groupName)
	if err != nil {
		return err
	}
	if err := validateTestURL(testURL, timeoutMilliseconds); err != nil {
		return err
	}
	proxies := group.Proxies()
	if len(proxies) == 0 {
		return fmt.Errorf("%w：代理组 %s 没有可测速节点", ErrNotFound, groupName)
	}
	if len(proxies) > 512 {
		proxies = proxies[:512]
	}

	// 桌面 Core 会同时测试整组节点；扩展内存预算很紧，固定四个 worker 控制握手峰值。
	jobs := make(chan C.Proxy)
	results := make(chan error, len(proxies))
	workerCount := min(4, len(proxies))
	var workers sync.WaitGroup
	for range workerCount {
		workers.Add(1)
		go func() {
			defer workers.Done()
			for proxy := range jobs {
				_, testError := testProxyURL(proxy, testURL, timeoutMilliseconds)
				results <- testError
			}
		}()
	}
	for _, proxy := range proxies {
		jobs <- proxy
	}
	close(jobs)
	workers.Wait()
	close(results)

	successCount := 0
	var lastError error
	for testError := range results {
		if testError == nil {
			successCount++
		} else {
			lastError = testError
		}
	}
	if successCount == 0 {
		return fmt.Errorf("整组测速全部失败：%w", lastError)
	}
	return nil
}

func (m *Manager) CloseConnection(handle uint64, connectionID string) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	if _, err := m.requireRunning(handle); err != nil {
		return err
	}
	connection := statistic.DefaultManager.Get(connectionID)
	if connection == nil {
		return fmt.Errorf("%w：连接 %s", ErrNotFound, connectionID)
	}
	return connection.Close()
}

func (m *Manager) CloseAllConnections(handle uint64) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	if _, err := m.requireRunning(handle); err != nil {
		return err
	}
	closeAllConnections()
	return nil
}

func (m *Manager) SetMode(handle uint64, mode TunnelMode) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	if _, err := m.requireRunning(handle); err != nil {
		return err
	}
	var mapped tunnel.TunnelMode
	switch mode {
	case TunnelModeGlobal:
		mapped = tunnel.Global
	case TunnelModeRule:
		mapped = tunnel.Rule
	case TunnelModeDirect:
		mapped = tunnel.Direct
	default:
		return fmt.Errorf("%w：未知代理模式 %d", ErrInvalidArgument, mode)
	}
	tunnel.SetMode(mapped)
	return nil
}

func (m *Manager) CopyJSON(handle uint64, section JSONSection, offset int, limit int) ([]byte, error) {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	current, err := m.requireInstance(handle)
	if err != nil {
		return nil, err
	}
	if offset < 0 || limit < 0 {
		return nil, fmt.Errorf("%w：分页参数不能为负数", ErrInvalidArgument)
	}
	switch section {
	case JSONSectionMetrics:
		return m.snapshotLocked(current)
	case JSONSectionProxies:
		return json.Marshal(proxyGroupsSnapshot())
	case JSONSectionConnections:
		return json.Marshal(connectionsSnapshot(limit))
	case JSONSectionRules:
		return json.Marshal(rulesSnapshot(offset, limit))
	case JSONSectionLogs:
		return json.Marshal(current.logsSnapshot(offset, limit))
	case JSONSectionRuleProviders:
		return json.Marshal(ruleProvidersSnapshot())
	case JSONSectionInspectionSessions:
		if current.inspector == nil {
			return json.Marshal(map[string]any{"total": 0, "offset": 0, "sessions": []any{}})
		}
		return current.inspector.SessionsJSON(offset, limit)
	case JSONSectionInspectionStatus:
		if current.inspector == nil {
			return json.Marshal(map[string]any{
				"enabled": false, "pressureLevel": 0, "activeSessions": 0,
				"capturedSessions": 0, "bodyCaptureEnabled": false,
				"rewriteEnabled": false, "rewriteGroups": 0,
				"rewriteRules": 0, "rewriteBodyEnabled": false,
			})
		}
		return current.inspector.StatusJSON()
	default:
		return nil, fmt.Errorf("%w：未知 JSON 区段 %d", ErrInvalidArgument, section)
	}
}

func (m *Manager) Snapshot(handle uint64) ([]byte, error) {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	current, err := m.requireInstance(handle)
	if err != nil {
		return nil, err
	}
	return m.snapshotLocked(current)
}

func (m *Manager) snapshotLocked(current *instance) ([]byte, error) {
	var runtimeStats runtime.MemStats
	runtime.ReadMemStats(&runtimeStats)
	uploadTotal, downloadTotal := statistic.DefaultManager.Total()
	activeConnections := 0
	statistic.DefaultManager.Range(func(statistic.Tracker) bool {
		activeConnections++
		return true
	})
	var residentBytes uint64
	if processMemory, memoryError := memory.GetMemoryInfo(int32(os.Getpid())); memoryError == nil {
		residentBytes = processMemory.RSS
	}

	return json.Marshal(Snapshot{
		Handle:            current.handle,
		State:             current.state,
		Stack:             current.runningStack,
		MihomoVersion:     C.Version,
		GoVersion:         runtime.Version(),
		MemoryLimitBytes:  current.memoryLimitBytes,
		HeapAllocBytes:    runtimeStats.HeapAlloc,
		HeapSysBytes:      runtimeStats.HeapSys,
		StackInUseBytes:   runtimeStats.StackInuse,
		RSSBytes:          residentBytes,
		NextGCBytes:       runtimeStats.NextGC,
		NumGC:             runtimeStats.NumGC,
		Goroutines:        runtime.NumGoroutine(),
		ActiveConnections: activeConnections,
		UploadTotal:       uploadTotal,
		DownloadTotal:     downloadTotal,
		Mode:              tunnel.Mode().String(),
	})
}

func ruleProvidersSnapshot() map[string]any {
	providers := make([]RuleProviderSnapshot, 0, len(tunnel.RuleProviders()))
	for _, provider := range tunnel.RuleProviders() {
		providers = append(providers, RuleProviderSnapshot{
			Name:        provider.Name(),
			VehicleType: provider.VehicleType().String(),
			Behavior:    provider.Behavior().String(),
			Count:       provider.Count(),
		})
	}
	sort.Slice(providers, func(left, right int) bool {
		return providers[left].Name < providers[right].Name
	})
	return map[string]any{"providers": providers}
}

func proxyGroupsSnapshot() map[string]any {
	const maximumNodesPerGroup = 512
	groups := make([]ProxyGroupSnapshot, 0)
	for _, proxy := range tunnel.Proxies() {
		group, isGroup := proxy.Adapter().(outboundgroup.ProxyGroup)
		if !isGroup {
			continue
		}
		groupProxies := group.Proxies()
		nodeCount := min(len(groupProxies), maximumNodesPerGroup)
		nodes := make([]ProxyNodeSnapshot, 0, nodeCount)
		for _, node := range groupProxies[:nodeCount] {
			delay := uint16(0)
			alive := true
			history := node.DelayHistory()
			if len(history) > 0 {
				delay = history[len(history)-1].Delay
				alive = delay > 0
			}
			nodes = append(nodes, ProxyNodeSnapshot{
				Name:  node.Name(),
				Type:  node.Type().String(),
				Alive: alive,
				Delay: delay,
			})
		}
		_, selectable := proxy.Adapter().(outboundgroup.SelectAble)
		groups = append(groups, ProxyGroupSnapshot{
			Name:       proxy.Name(),
			Type:       proxy.Type().String(),
			Now:        group.Now(),
			Selectable: selectable,
			Hidden:     group.Hidden(),
			Icon:       group.Icon(),
			Nodes:      nodes,
			Truncated:  len(groupProxies) > nodeCount,
		})
	}
	sort.Slice(groups, func(left, right int) bool { return groups[left].Name < groups[right].Name })
	return map[string]any{"groups": groups}
}

func connectionsSnapshot(requestedLimit int) map[string]any {
	limit := requestedLimit
	if limit == 0 || limit > 512 {
		limit = 512
	}
	connections := make([]ConnectionSnapshot, 0, limit)
	total := 0
	statistic.DefaultManager.Range(func(connection statistic.Tracker) bool {
		total++
		if len(connections) >= limit {
			return true
		}
		info := connection.Info()
		metadata := info.Metadata
		snapshot := ConnectionSnapshot{
			ID:            connection.ID(),
			UploadBytes:   info.UploadTotal.Load(),
			DownloadBytes: info.DownloadTotal.Load(),
			StartedAt:     info.Start.Format(time.RFC3339Nano),
			Chains:        []string(info.Chain),
			Rule:          info.Rule,
			RulePayload:   info.RulePayload,
		}
		if metadata != nil {
			snapshot.Network = metadata.NetWork.String()
			snapshot.Source = metadata.SourceAddress()
			snapshot.Destination = metadata.RemoteAddress()
			snapshot.Host = metadata.Host
			snapshot.Process = metadata.Process
		}
		connections = append(connections, snapshot)
		return true
	})
	sort.Slice(connections, func(left, right int) bool {
		return connections[left].StartedAt > connections[right].StartedAt
	})
	uploadTotal, downloadTotal := statistic.DefaultManager.Total()
	return map[string]any{
		"uploadTotal":   uploadTotal,
		"downloadTotal": downloadTotal,
		"total":         total,
		"truncated":     total > len(connections),
		"connections":   connections,
	}
}

func rulesSnapshot(offset int, requestedLimit int) map[string]any {
	rules := tunnel.Rules()
	if offset > len(rules) {
		offset = len(rules)
	}
	limit := requestedLimit
	if limit == 0 || limit > 500 {
		limit = 200
	}
	end := min(offset+limit, len(rules))
	page := make([]RuleSnapshot, 0, end-offset)
	for index := offset; index < end; index++ {
		rule := rules[index]
		page = append(page, RuleSnapshot{
			Index:    index,
			Type:     rule.RuleType().String(),
			Payload:  rule.Payload(),
			Outbound: rule.Adapter(),
		})
	}
	return map[string]any{
		"total":  len(rules),
		"offset": offset,
		"rules":  page,
	}
}

func (current *instance) startLogCollector() {
	subscription := mlog.Subscribe()
	current.stopLogCollector = func() {
		mlog.UnSubscribe(subscription)
	}
	go func() {
		for event := range subscription {
			entry := LogEntry{
				Timestamp: time.Now().Format(time.RFC3339Nano),
				Level:     event.Type(),
				Message:   event.Payload,
			}
			current.logMutex.Lock()
			if len(current.logs) == 500 {
				copy(current.logs, current.logs[1:])
				current.logs[len(current.logs)-1] = entry
			} else {
				current.logs = append(current.logs, entry)
			}
			current.logMutex.Unlock()
		}
	}()
}

func (current *instance) stopLogs() {
	if current.stopLogCollector != nil {
		current.stopLogCollector()
		current.stopLogCollector = nil
	}
}

func (current *instance) logsSnapshot(offset int, requestedLimit int) map[string]any {
	current.logMutex.Lock()
	defer current.logMutex.Unlock()
	limit := requestedLimit
	if limit == 0 || limit > 500 {
		limit = 200
	}
	if offset > len(current.logs) {
		offset = len(current.logs)
	}
	end := min(offset+limit, len(current.logs))
	entries := append([]LogEntry(nil), current.logs[offset:end]...)
	return map[string]any{
		"total":  len(current.logs),
		"offset": offset,
		"logs":   entries,
	}
}

func (m *Manager) TrimMemory(handle uint64) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()
	current, err := m.requireInstance(handle)
	if err != nil {
		return err
	}
	current.logMutex.Lock()
	current.logs = nil
	current.logMutex.Unlock()
	if current.inspector != nil {
		current.inspector.Trim()
	}
	runtime.GC()
	debug.FreeOSMemory()
	return nil
}

func (m *Manager) SetMemoryLimit(handle uint64, memoryLimitBytes int64) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()
	current, err := m.requireInstance(handle)
	if err != nil {
		return err
	}
	if memoryLimitBytes < 16*1_048_576 || memoryLimitBytes > 128*1_048_576 {
		return fmt.Errorf("%w：Go 内存软限制必须处于 16–128 MiB", ErrInvalidArgument)
	}
	debug.SetMemoryLimit(memoryLimitBytes)
	current.memoryLimitBytes = memoryLimitBytes
	return nil
}

func (m *Manager) requireInstance(handle uint64) (*instance, error) {
	if handle == 0 || m.instance == nil || m.instance.handle != handle {
		return nil, fmt.Errorf("%w：Core 句柄 %d", ErrNotFound, handle)
	}
	return m.instance, nil
}

func (m *Manager) requireRunning(handle uint64) (*instance, error) {
	current, err := m.requireInstance(handle)
	if err != nil {
		return nil, err
	}
	if current.state != StateRunning {
		return nil, fmt.Errorf("%w：当前状态为 %s", ErrInvalidState, current.state)
	}
	return current, nil
}

func findProxyGroup(groupName string) (outboundgroup.ProxyGroup, error) {
	proxy, exists := tunnel.Proxies()[groupName]
	if !exists {
		return nil, fmt.Errorf("%w：代理组 %s", ErrNotFound, groupName)
	}
	group, isGroup := proxy.Adapter().(outboundgroup.ProxyGroup)
	if !isGroup {
		return nil, fmt.Errorf("%w：%s 不是代理组", ErrInvalidArgument, groupName)
	}
	return group, nil
}

func testProxyURL(proxy C.Proxy, testURL string, timeoutMilliseconds int) (uint16, error) {
	if err := validateTestURL(testURL, timeoutMilliseconds); err != nil {
		return 0, err
	}
	ctx, cancel := context.WithTimeout(
		context.Background(),
		time.Duration(timeoutMilliseconds)*time.Millisecond,
	)
	defer cancel()
	delay, err := proxy.URLTest(ctx, testURL, nil)
	if err != nil {
		return 0, err
	}
	if delay == 0 {
		return 0, errors.New("测速没有返回有效延迟")
	}
	return delay, nil
}

func validateTestURL(testURL string, timeoutMilliseconds int) error {
	if len(testURL) == 0 || len(testURL) > 2_048 {
		return fmt.Errorf("%w：测速地址长度无效", ErrInvalidArgument)
	}
	parsedURL, err := url.ParseRequestURI(testURL)
	if err != nil || parsedURL.Host == "" || (parsedURL.Scheme != "http" && parsedURL.Scheme != "https") {
		return fmt.Errorf("%w：测速地址必须是 HTTP 或 HTTPS URL", ErrInvalidArgument)
	}
	if timeoutMilliseconds < 500 || timeoutMilliseconds > 30_000 {
		return fmt.Errorf("%w：测速超时必须处于 500–30000 毫秒", ErrInvalidArgument)
	}
	return nil
}

func validateConfigPath(configDirectory string, configPath string) (string, string, error) {
	if strings.TrimSpace(configDirectory) == "" || strings.TrimSpace(configPath) == "" {
		return "", "", fmt.Errorf("%w：配置目录和路径不能为空", ErrInvalidArgument)
	}
	resolvedDirectory, err := filepath.EvalSymlinks(configDirectory)
	if err != nil {
		return "", "", fmt.Errorf("%w：解析配置目录：%v", ErrInvalidArgument, err)
	}
	resolvedConfig, err := filepath.EvalSymlinks(configPath)
	if err != nil {
		return "", "", fmt.Errorf("%w：解析配置文件：%v", ErrInvalidArgument, err)
	}
	relativePath, err := filepath.Rel(resolvedDirectory, resolvedConfig)
	if err != nil || !filepath.IsLocal(relativePath) {
		return "", "", fmt.Errorf("%w：配置文件必须位于配置目录内", ErrInvalidArgument)
	}
	fileInfo, err := os.Stat(resolvedConfig)
	if err != nil || !fileInfo.Mode().IsRegular() {
		return "", "", fmt.Errorf("%w：配置文件不是普通文件", ErrInvalidArgument)
	}
	if fileInfo.Size() > maximumConfigBytes {
		return "", "", fmt.Errorf("%w：规范化配置超过 16 MiB", ErrInvalidArgument)
	}
	return resolvedDirectory, resolvedConfig, nil
}

func loadCanonicalConfig(configPath string) (*config.Config, LC.Tun, error) {
	configFile, err := os.Open(configPath)
	if err != nil {
		return nil, LC.Tun{}, err
	}
	defer configFile.Close()

	rawConfig := config.DefaultRawConfig()
	decoder := json.NewDecoder(io.LimitReader(configFile, maximumConfigBytes+1))
	if err := decoder.Decode(rawConfig); err != nil {
		return nil, LC.Tun{}, fmt.Errorf("解析规范化 JSON：%w", err)
	}
	var trailingValue any
	if err := decoder.Decode(&trailingValue); !errors.Is(err, io.EOF) {
		return nil, LC.Tun{}, errors.New("规范化 JSON 包含多余内容")
	}

	parsedConfig, err := config.ParseRawConfig(rawConfig)
	if err != nil {
		return nil, LC.Tun{}, err
	}
	tunConfig := parsedConfig.General.Tun
	parsedConfig.General.Port = 0
	parsedConfig.General.SocksPort = 0
	parsedConfig.General.RedirPort = 0
	parsedConfig.General.TProxyPort = 0
	parsedConfig.General.MixedPort = 0
	parsedConfig.General.ShadowSocksConfig = ""
	parsedConfig.General.VmessConfig = ""
	parsedConfig.General.TuicServer.Enable = false
	parsedConfig.General.Tun.Enable = false
	parsedConfig.General.GeoAutoUpdate = false
	parsedConfig.General.FindProcessMode = process.FindProcessOff
	parsedConfig.Listeners = map[string]C.InboundListener{}
	return parsedConfig, tunConfig, nil
}

func mapStack(stack Stack) (C.TUNStack, error) {
	switch stack {
	case StackSystem:
		return C.TunSystem, nil
	case StackMixed:
		return C.TunMixed, nil
	case StackGVisor:
		return C.TunGvisor, nil
	case StackMIPS:
		return C.TunMips, nil
	default:
		return C.TunSystem, fmt.Errorf("%w：未知 TUN 栈 %d", ErrInvalidArgument, stack)
	}
}

func closeAllConnections() {
	statistic.DefaultManager.Range(func(connection statistic.Tracker) bool {
		_ = connection.Close()
		return true
	})
}
