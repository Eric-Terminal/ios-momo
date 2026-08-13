package mobilecore

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"strings"
	"sync"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/component/memory"
	"github.com/metacubex/mihomo/component/process"
	"github.com/metacubex/mihomo/component/profile/cachefile"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	LC "github.com/metacubex/mihomo/listener/config"
	singtun "github.com/metacubex/mihomo/listener/sing_tun"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/tunnel/statistic"
	"golang.org/x/sys/unix"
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
)

type Snapshot struct {
	Handle            uint64 `json:"handle"`
	State             State  `json:"state"`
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
}

type instance struct {
	handle              uint64
	state               State
	parsedConfig        *config.Config
	tunConfig           LC.Tun
	tunListener         *singtun.Listener
	configApplied       bool
	memoryLimitBytes    int64
	previousMemoryLimit int64
	previousGCPercent   int
	previousMaxProcs    int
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
	m.instance = &instance{
		handle:              handle,
		state:               StateCreated,
		parsedConfig:        parsedConfig,
		tunConfig:           tunConfig,
		memoryLimitBytes:    memoryLimitBytes,
		previousMemoryLimit: previousMemoryLimit,
		previousGCPercent:   previousGCPercent,
		previousMaxProcs:    previousMaxProcs,
	}
	restoreRuntime = false
	return handle, nil
}

func (m *Manager) Start(handle uint64, tunnelFileDescriptor int, stack Stack, mtu uint32) error {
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
	// iOS 的路由和接口生命周期由 Network Extension 管理，Core 只消费已经建立的 utun。
	tunConfig.AutoRoute = false
	tunConfig.AutoRedirect = false
	tunConfig.AutoDetectInterface = false

	tunListener, err := singtun.New(tunConfig, tunnel.Tunnel)
	if err != nil {
		return fmt.Errorf("启动 TUN：%w", err)
	}
	current.tunListener = tunListener
	current.state = StateRunning
	debug.FreeOSMemory()
	return nil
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
	closeAllConnections()
	if current.configApplied && current.state != StateStopped {
		executor.Shutdown()
	}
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

func (m *Manager) Snapshot(handle uint64) ([]byte, error) {
	m.mutex.Lock()
	defer m.mutex.Unlock()

	current, err := m.requireInstance(handle)
	if err != nil {
		return nil, err
	}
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
	})
}

func (m *Manager) TrimMemory(handle uint64) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()
	if _, err := m.requireInstance(handle); err != nil {
		return err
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
