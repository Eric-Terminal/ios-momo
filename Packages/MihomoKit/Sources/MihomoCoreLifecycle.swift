import AppCore
import Foundation

public protocol MihomoCoreBackend: Sendable {
    func create(configDirectory: String, stack: ProxyStack, tunnelFileDescriptor: Int32) throws -> UInt64
    func start(handle: UInt64) throws
    func stop(handle: UInt64) throws
    func destroy(handle: UInt64)
}

public actor MihomoCoreLifecycle<Backend: MihomoCoreBackend> {
    public private(set) var state = MihomoCoreState.idle

    private let backend: Backend
    private var handle: UInt64?

    public init(backend: Backend) {
        self.backend = backend
    }

    public func start(
        configDirectory: String,
        stack: ProxyStack,
        tunnelFileDescriptor: Int32
    ) throws {
        guard state == .idle else {
            throw MihomoCoreLifecycleError.invalidTransition(from: state, operation: "start")
        }

        state = .starting
        let newHandle: UInt64
        do {
            newHandle = try backend.create(
                configDirectory: configDirectory,
                stack: stack,
                tunnelFileDescriptor: tunnelFileDescriptor
            )
            handle = newHandle
            try backend.start(handle: newHandle)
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
