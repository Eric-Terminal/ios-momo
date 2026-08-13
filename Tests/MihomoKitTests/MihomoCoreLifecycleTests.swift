import Foundation
import MihomoKit
import RuntimeCore
import Testing

@Test("Core 生命周期严格创建、启动、停止并销毁一次")
func coreLifecycle() async throws {
    let recorder = BackendRecorder()
    let lifecycle = MihomoCoreLifecycle(backend: RecordingBackend(recorder: recorder))

    try await lifecycle.start(configuration: testConfiguration)
    #expect(await lifecycle.state == .running)
    try await lifecycle.reload(
        configDirectory: "/runtime/generation-2",
        configPath: "/runtime/generation-2/canonical.json"
    )
    try await lifecycle.closeAllConnections()
    try await lifecycle.setMode(.direct)
    try await lifecycle.stop()
    #expect(await lifecycle.state == .idle)
    #expect(
        recorder.events == [
            "create:/runtime/generation-1/canonical.json",
            "inspection:7:4",
            "start:7:system:42",
            "reload:7:/runtime/generation-2/canonical.json",
            "close-all:7",
            "mode:7:direct",
            "stop:7",
            "destroy:7",
        ]
    )
}

@Test("Core 启动失败也会销毁已创建句柄")
func failedStartDestroysHandle() async {
    let recorder = BackendRecorder()
    let lifecycle = MihomoCoreLifecycle(
        backend: RecordingBackend(recorder: recorder, failStart: true)
    )

    await #expect(throws: TestBackendError.startFailed) {
        try await lifecycle.start(configuration: testConfiguration)
    }
    #expect(await lifecycle.state == .idle)
    #expect(
        recorder.events == [
            "create:/runtime/generation-1/canonical.json",
            "inspection:7:4",
            "start:7:system:42",
            "destroy:7",
        ]
    )
}

private let testConfiguration = MihomoCoreStartConfiguration(
    configDirectory: "/runtime/generation-1",
    configPath: "/runtime/generation-1/canonical.json",
    stack: .system,
    tunnelFileDescriptor: 42,
    inspectionConfiguration: Data("mitm".utf8)
)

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

    func create(
        configDirectory: String,
        configPath: String,
        memoryLimitBytes: Int64,
        gcPercent: Int32
    ) throws -> UInt64 {
        recorder.append("create:\(configPath)")
        return 7
    }

    func start(
        handle: UInt64,
        tunnelFileDescriptor: Int32,
        stack: ProxyStack,
        dataPath: MihomoCoreDataPath,
        mtu: UInt32
    ) throws {
        recorder.append("start:\(handle):\(stack.rawValue):\(tunnelFileDescriptor)")
        if failStart {
            throw TestBackendError.startFailed
        }
    }

    func configureInspection(handle: UInt64, configuration: Data) throws {
        recorder.append("inspection:\(handle):\(configuration.count)")
    }

    func stop(handle: UInt64) throws {
        recorder.append("stop:\(handle)")
    }

    func reload(handle: UInt64, configDirectory: String, configPath: String) throws {
        recorder.append("reload:\(handle):\(configPath)")
    }

    func destroy(handle: UInt64) {
        recorder.append("destroy:\(handle)")
    }

    func trimMemory(handle: UInt64) throws {
        recorder.append("trim:\(handle)")
    }

    func setMemoryLimit(handle: UInt64, bytes: Int64) throws {
        recorder.append("limit:\(handle):\(bytes)")
    }

    func setInspectionPressure(handle: UInt64, level: MihomoInspectionPressure) throws {
        recorder.append("inspection-pressure:\(handle):\(level.rawValue)")
    }

    func clearInspectionSessions(handle: UInt64) throws {
        recorder.append("inspection-clear:\(handle)")
    }

    func copyJSON(
        handle: UInt64,
        section: MihomoCoreJSONSection,
        offset: Int32,
        limit: Int32
    ) throws -> Data {
        recorder.append("json:\(handle):\(section.rawValue):\(offset):\(limit)")
        return Data("{}".utf8)
    }

    func selectProxy(handle: UInt64, groupName: String, proxyName: String) throws {
        recorder.append("select:\(handle):\(groupName):\(proxyName)")
    }

    func testProxy(
        handle: UInt64,
        groupName: String,
        proxyName: String,
        testURL: String,
        timeoutMilliseconds: Int32
    ) throws -> UInt16 {
        recorder.append("test:\(handle):\(groupName):\(proxyName)")
        return 20
    }

    func testProxyGroup(
        handle: UInt64,
        groupName: String,
        testURL: String,
        timeoutMilliseconds: Int32
    ) throws {
        recorder.append("test-group:\(handle):\(groupName)")
    }

    func closeConnection(handle: UInt64, connectionID: String) throws {
        recorder.append("close:\(handle):\(connectionID)")
    }

    func closeAllConnections(handle: UInt64) throws {
        recorder.append("close-all:\(handle)")
    }

    func setMode(handle: UInt64, mode: MihomoTunnelMode) throws {
        recorder.append("mode:\(handle):\(mode.rawValue)")
    }
}

private enum TestBackendError: Error {
    case startFailed
}
