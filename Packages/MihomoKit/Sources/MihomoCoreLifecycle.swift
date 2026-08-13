import AppCore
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
        mtu: UInt32
    ) throws
    func stop(handle: UInt64) throws
    func destroy(handle: UInt64)
    func trimMemory(handle: UInt64) throws
    func setMemoryLimit(handle: UInt64, bytes: Int64) throws
}

public struct MihomoCoreStartConfiguration: Equatable, Sendable {
    public let configDirectory: String
    public let configPath: String
    public let stack: ProxyStack
    public let tunnelFileDescriptor: Int32
    public let memoryLimitBytes: Int64
    public let gcPercent: Int32
    public let mtu: UInt32

    public init(
        configDirectory: String,
        configPath: String,
        stack: ProxyStack,
        tunnelFileDescriptor: Int32,
        memoryLimitBytes: Int64 = 34 * 1_048_576,
        gcPercent: Int32 = 50,
        mtu: UInt32 = 9_000
    ) {
        self.configDirectory = configDirectory
        self.configPath = configPath
        self.stack = stack
        self.tunnelFileDescriptor = tunnelFileDescriptor
        self.memoryLimitBytes = memoryLimitBytes
        self.gcPercent = gcPercent
        self.mtu = mtu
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
            try backend.start(
                handle: newHandle,
                tunnelFileDescriptor: configuration.tunnelFileDescriptor,
                stack: configuration.stack,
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
