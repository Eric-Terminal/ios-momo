import RuntimeCore
import Foundation

public protocol MihomoCoreBackend: Sendable {
    func create(
        configDirectory: String,
        configPath: String,
        memoryLimitBytes: Int64,
        gcPercent: Int32
    ) throws -> UInt64
    func start(
        handle: UInt64,
        tunnelFileDescriptor: Int32,
        stack: ProxyStack,
        dataPath: MihomoCoreDataPath,
        mtu: UInt32
    ) throws
    func configureInspection(handle: UInt64, configuration: Data) throws
    func reload(handle: UInt64, configDirectory: String, configPath: String) throws
    func stop(handle: UInt64) throws
    func destroy(handle: UInt64)
    func trimMemory(handle: UInt64) throws
    func setMemoryLimit(handle: UInt64, bytes: Int64) throws
    func setInspectionPressure(handle: UInt64, level: MihomoInspectionPressure) throws
    func clearInspectionSessions(handle: UInt64) throws
    func copyJSON(
        handle: UInt64,
        section: MihomoCoreJSONSection,
        offset: Int32,
        limit: Int32
    ) throws -> Data
    func selectProxy(handle: UInt64, groupName: String, proxyName: String) throws
    func testProxy(
        handle: UInt64,
        groupName: String,
        proxyName: String,
        testURL: String,
        timeoutMilliseconds: Int32
    ) throws -> UInt16
    func testProxyGroup(
        handle: UInt64,
        groupName: String,
        testURL: String,
        timeoutMilliseconds: Int32
    ) throws
    func closeConnection(handle: UInt64, connectionID: String) throws
    func closeAllConnections(handle: UInt64) throws
    func setMode(handle: UInt64, mode: MihomoTunnelMode) throws
}

public enum MihomoCoreJSONSection: Int32, Sendable {
    case metrics
    case proxies
    case connections
    case rules
    case logs
    case ruleProviders
    case inspectionSessions
    case inspectionStatus
}

public enum MihomoInspectionPressure: Int32, Sendable {
    case normal
    case cleanup
    case emergency
    case disabled
}

public enum MihomoCoreDataPath: Int32, Equatable, Sendable {
    case directUTUN
    case packetFlow
}

public struct MihomoCoreStartConfiguration: Equatable, Sendable {
    public let configDirectory: String
    public let configPath: String
    public let stack: ProxyStack
    public let tunnelFileDescriptor: Int32
    public let dataPath: MihomoCoreDataPath
    public let memoryLimitBytes: Int64
    public let gcPercent: Int32
    public let mtu: UInt32
    public let inspectionConfiguration: Data?

    public init(
        configDirectory: String,
        configPath: String,
        stack: ProxyStack,
        tunnelFileDescriptor: Int32,
        dataPath: MihomoCoreDataPath = .directUTUN,
        memoryLimitBytes: Int64 = 34 * 1_048_576,
        gcPercent: Int32 = 50,
        mtu: UInt32 = 9_000,
        inspectionConfiguration: Data? = nil
    ) {
        self.configDirectory = configDirectory
        self.configPath = configPath
        self.stack = stack
        self.tunnelFileDescriptor = tunnelFileDescriptor
        self.dataPath = dataPath
        self.memoryLimitBytes = memoryLimitBytes
        self.gcPercent = gcPercent
        self.mtu = mtu
        self.inspectionConfiguration = inspectionConfiguration
    }
}

public actor MihomoCoreLifecycle<Backend: MihomoCoreBackend> {
    public private(set) var state = MihomoCoreState.idle

    private let backend: Backend
    private var handle: UInt64?

    public init(backend: Backend) {
        self.backend = backend
    }

    public func start(configuration: MihomoCoreStartConfiguration) throws {
        guard state == .idle else {
            throw MihomoCoreLifecycleError.invalidTransition(from: state, operation: "start")
        }

        state = .starting
        let newHandle: UInt64
        do {
            newHandle = try backend.create(
                configDirectory: configuration.configDirectory,
                configPath: configuration.configPath,
                memoryLimitBytes: configuration.memoryLimitBytes,
                gcPercent: configuration.gcPercent
            )
            handle = newHandle
            if let inspectionConfiguration = configuration.inspectionConfiguration {
                try backend.configureInspection(
                    handle: newHandle,
                    configuration: inspectionConfiguration
                )
            }
            try backend.start(
                handle: newHandle,
                tunnelFileDescriptor: configuration.tunnelFileDescriptor,
                stack: configuration.stack,
                dataPath: configuration.dataPath,
                mtu: configuration.mtu
            )
            state = .running
        } catch {
            if let handle {
                backend.destroy(handle: handle)
                self.handle = nil
            }
            state = .idle
            throw error
        }
    }

    public func stop() throws {
        guard let handle else {
            if state == .idle {
                return
            }
            throw MihomoCoreLifecycleError.invalidTransition(from: state, operation: "stop")
        }
        guard state == .running else {
            throw MihomoCoreLifecycleError.invalidTransition(from: state, operation: "stop")
        }

        state = .stopping
        do {
            try backend.stop(handle: handle)
            backend.destroy(handle: handle)
            self.handle = nil
            state = .idle
        } catch {
            // 即使 Core 停止返回错误，也必须释放 Swift 持有的句柄，避免下一次启动复用脏状态。
            backend.destroy(handle: handle)
            self.handle = nil
            state = .idle
            throw error
        }
    }

    public func reload(configDirectory: String, configPath: String) throws {
        guard let handle, state == .running else {
            throw MihomoCoreLifecycleError.invalidTransition(from: state, operation: "reload")
        }
        try backend.reload(
            handle: handle,
            configDirectory: configDirectory,
            configPath: configPath
        )
    }

    public func trimMemory() throws {
        guard let handle, state == .running else {
            return
        }
        try backend.trimMemory(handle: handle)
    }

    public func setMemoryLimit(bytes: Int64) throws {
        guard let handle, state == .running else {
            return
        }
        try backend.setMemoryLimit(handle: handle, bytes: bytes)
    }

    public func setInspectionPressure(_ level: MihomoInspectionPressure) throws {
        guard let handle, state == .running else { return }
        try backend.setInspectionPressure(handle: handle, level: level)
    }

    public func clearInspectionSessions() throws {
        guard let handle, state == .running else {
            throw MihomoCoreLifecycleError.invalidTransition(
                from: state,
                operation: "clearInspectionSessions"
            )
        }
        try backend.clearInspectionSessions(handle: handle)
    }

    public func copyJSON(
        section: MihomoCoreJSONSection,
        offset: Int32 = 0,
        limit: Int32 = 0
    ) throws -> Data {
        guard let handle, state == .running else {
            throw MihomoCoreLifecycleError.invalidTransition(from: state, operation: "copyJSON")
        }
        return try backend.copyJSON(
            handle: handle,
            section: section,
            offset: offset,
            limit: limit
        )
    }

    public func selectProxy(groupName: String, proxyName: String) throws {
        guard let handle, state == .running else {
            throw MihomoCoreLifecycleError.invalidTransition(from: state, operation: "selectProxy")
        }
        try backend.selectProxy(handle: handle, groupName: groupName, proxyName: proxyName)
    }

    public func testProxy(
        groupName: String,
        proxyName: String,
        testURL: String,
        timeoutMilliseconds: Int32
    ) throws -> UInt16 {
        guard let handle, state == .running else {
            throw MihomoCoreLifecycleError.invalidTransition(from: state, operation: "testProxy")
        }
        return try backend.testProxy(
            handle: handle,
            groupName: groupName,
            proxyName: proxyName,
            testURL: testURL,
            timeoutMilliseconds: timeoutMilliseconds
        )
    }

    public func testProxyGroup(
        groupName: String,
        testURL: String,
        timeoutMilliseconds: Int32
    ) throws {
        guard let handle, state == .running else {
            throw MihomoCoreLifecycleError.invalidTransition(
                from: state,
                operation: "testProxyGroup"
            )
        }
        try backend.testProxyGroup(
            handle: handle,
            groupName: groupName,
            testURL: testURL,
            timeoutMilliseconds: timeoutMilliseconds
        )
    }

    public func closeConnection(connectionID: String) throws {
        guard let handle, state == .running else {
            throw MihomoCoreLifecycleError.invalidTransition(from: state, operation: "closeConnection")
        }
        try backend.closeConnection(handle: handle, connectionID: connectionID)
    }

    public func closeAllConnections() throws {
        guard let handle, state == .running else {
            throw MihomoCoreLifecycleError.invalidTransition(
                from: state,
                operation: "closeAllConnections"
            )
        }
        try backend.closeAllConnections(handle: handle)
    }

    public func setMode(_ mode: MihomoTunnelMode) throws {
        guard let handle, state == .running else {
            throw MihomoCoreLifecycleError.invalidTransition(from: state, operation: "setMode")
        }
        try backend.setMode(handle: handle, mode: mode)
    }
}

public enum MihomoCoreState: String, Equatable, Sendable {
    case idle
    case starting
    case running
    case stopping
}

public enum MihomoCoreLifecycleError: LocalizedError, Equatable {
    case invalidTransition(from: MihomoCoreState, operation: String)

    public var errorDescription: String? {
        switch self {
        case let .invalidTransition(state, operation):
            "mihomo Core 无法在 \(state.rawValue) 状态执行 \(operation)。"
        }
    }
}
