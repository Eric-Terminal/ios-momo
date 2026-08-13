import Foundation
import Testing
import TrafficInspectionCore

private final class MemorySecretStore: TrafficInspectionSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?
    private var loads = 0

    var loadCount: Int { lock.withLock { loads } }

    func savePrivateKey(_ data: Data, accessGroup: String) {
        lock.withLock { value = data }
    }

    func loadPrivateKey(accessGroup: String) -> Data? {
        lock.withLock {
            loads += 1
            return value
        }
    }

    func deletePrivateKey(accessGroup: String) {
        lock.withLock { value = nil }
    }
}

@Test("关闭解密时不会把 CA 私钥取入扩展配置")
func disabledRuntimeConfigurationDoesNotLoadPrivateKey() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let secrets = MemorySecretStore()
    let store = TrafficInspectionStore(
        appGroupContainerURL: root,
        accessGroup: "group.test.inspection",
        secrets: secrets
    )
    _ = try await store.generateAuthority()

    let data = try await store.runtimeConfigurationData()
    let configuration = try JSONDecoder().decode(
        TrafficInspectionRuntimeConfiguration.self,
        from: data
    )
    #expect(configuration.caCertificateDER == nil)
    #expect(configuration.caPrivateKeyDER == nil)
    #expect(secrets.loadCount == 0)
}

@Test("会话分页兼容 Go RFC3339 纳秒时间")
func sessionStoreDecodesGoTimestamp() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let json = """
    {"id":"1","startedAt":"2026-08-13T11:52:00.123456789Z","completedAt":"2026-08-13T11:52:00.223456789Z","method":"GET","scheme":"https","host":"example.com","path":"/","statusCode":200,"protocol":"HTTP/2.0","requestBytes":0,"responseBytes":2,"durationMilliseconds":100,"requestBodyTruncated":false,"responseBodyTruncated":false}
    """
    try Data(json.utf8).write(to: root.appendingPathComponent("sessions-000001.jsonl"))

    let page = try TrafficInspectionSessionStore(directoryURL: root).page()
    #expect(page.sessions.count == 1)
    #expect(page.sessions.first?.host == "example.com")
}

@Test("运行配置只在内存中组合私钥")
func runtimeConfigurationKeepsPrivateKeyOutOfFiles() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let secrets = MemorySecretStore()
    let store = TrafficInspectionStore(
        appGroupContainerURL: root,
        accessGroup: "group.test.inspection",
        secrets: secrets
    )
    _ = try await store.generateAuthority()
    try await store.savePolicy(
        TrafficInspectionPolicy(enabled: true, includedDomains: ["example.com"])
    )

    let data = try await store.runtimeConfigurationData()
    let configuration = try JSONDecoder().decode(
        TrafficInspectionRuntimeConfiguration.self,
        from: data
    )
    let privateKey = try #require(configuration.caPrivateKeyDER)
    #expect(!privateKey.isEmpty)

    let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
    while let file = enumerator?.nextObject() as? URL {
        if file.hasDirectoryPath { continue }
        #expect(!(try Data(contentsOf: file)).contains(privateKey))
    }
}
