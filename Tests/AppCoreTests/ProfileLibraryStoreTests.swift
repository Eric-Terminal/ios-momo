import AppCore
import Foundation
import Testing

@Test("配置元数据与源 YAML 分开保存并可更新")
func saveAndUpdateProfile() throws {
    try withProfileTemporaryDirectory { rootURL in
        let store = ProfileLibraryStore(rootURL: rootURL)
        var profile = ConfigurationProfile(
            name: "机场 A",
            sourceKind: .localFile,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try store.saveProfile(profile, sourceYAML: "rules: [MATCH,DIRECT]")

        profile.name = "机场 A（更新）"
        try store.saveProfile(profile, sourceYAML: "rules: [DOMAIN,example.com,DIRECT]")

        #expect(try store.loadProfiles() == [profile])
        #expect(try store.loadSource(profileID: profile.id).contains("example.com"))
    }
}

@Test("删除配置同时删除源 YAML")
func deleteProfileAndSource() throws {
    try withProfileTemporaryDirectory { rootURL in
        let store = ProfileLibraryStore(rootURL: rootURL)
        let profile = ConfigurationProfile(name: "待删除", sourceKind: .clipboard)
        try store.saveProfile(profile, sourceYAML: "rules: []")
        try store.deleteProfile(profileID: profile.id)

        #expect(try store.loadProfiles().isEmpty)
        #expect(throws: CocoaError.self) {
            try store.loadSource(profileID: profile.id)
        }
    }
}

private func withProfileTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ios-clash-profile-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}
