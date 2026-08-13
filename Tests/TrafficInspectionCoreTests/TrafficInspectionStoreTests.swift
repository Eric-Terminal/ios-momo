import Foundation
import Testing
import TrafficInspectionCore

private final class MemorySecretStore: TrafficInspectionSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?

    func savePrivateKey(_ data: Data, accessGroup: String) {
        lock.withLock { value = data }
    }

    func loadPrivateKey(accessGroup: String) -> Data? {
        lock.withLock { value }
    }

    func deletePrivateKey(accessGroup: String) {
        lock.withLock { value = nil }
    }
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
