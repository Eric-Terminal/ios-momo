import AppCore
import Foundation
import MihomoKit
import Testing

@Test("Core 生命周期严格创建、启动、停止并销毁一次")
func coreLifecycle() async throws {
    let recorder = BackendRecorder()
    let lifecycle = MihomoCoreLifecycle(backend: RecordingBackend(recorder: recorder))

    try await lifecycle.start(
        configDirectory: "/runtime/generation-1",
        stack: .system,
        tunnelFileDescriptor: 42
    )
    #expect(await lifecycle.state == .running)
    try await lifecycle.stop()
    #expect(await lifecycle.state == .idle)
    #expect(recorder.events == ["create:system:42", "start:7", "stop:7", "destroy:7"])
}

@Test("Core 启动失败也会销毁已创建句柄")
func failedStartDestroysHandle() async {
    let recorder = BackendRecorder()
    let lifecycle = MihomoCoreLifecycle(
        backend: RecordingBackend(recorder: recorder, failStart: true)
    )

    await #expect(throws: TestBackendError.startFailed) {
        try await lifecycle.start(
            configDirectory: "/runtime/generation-1",
            stack: .system,
            tunnelFileDescriptor: 42
        )
    }
    #expect(await lifecycle.state == .idle)
    #expect(recorder.events == ["create:system:42", "start:7", "destroy:7"])
}

private final class BackendRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var events: [String] {
        lock.withLock { storage }
    }

    func append(_ event: String) {
        lock.withLock { storage.append(event) }
    }
}

private struct RecordingBackend: MihomoCoreBackend {
    let recorder: BackendRecorder
    var failStart = false

    func create(configDirectory: String, stack: ProxyStack, tunnelFileDescriptor: Int32) throws -> UInt64 {
        recorder.append("create:\(stack.rawValue):\(tunnelFileDescriptor)")
        return 7
    }

    func start(handle: UInt64) throws {
        recorder.append("start:\(handle)")
        if failStart {
            throw TestBackendError.startFailed
        }
    }

    func stop(handle: UInt64) throws {
        recorder.append("stop:\(handle)")
    }

    func destroy(handle: UInt64) {
        recorder.append("destroy:\(handle)")
    }
}

private enum TestBackendError: Error {
    case startFailed
}
