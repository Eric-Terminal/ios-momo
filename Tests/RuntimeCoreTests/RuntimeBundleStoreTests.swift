import RuntimeCore
import Foundation
import Testing

@Test("运行配置原子提交后可以校验并读取")
func commitAndLoadRuntimeBundle() throws {
    try withTemporaryDirectory { rootURL in
        let store = RuntimeBundleStore(rootURL: rootURL)
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let manifest = try store.commit(
            generation: "generation-1",
            payloads: [
                RuntimeBundlePayload(relativePath: "rules.bin", data: Data([1, 2, 3])),
                RuntimeBundlePayload(relativePath: "metadata/general.json", data: Data("{}".utf8)),
            ],
            createdAt: createdAt
        )

        let loaded = try store.loadCurrent()
        #expect(loaded.manifest == manifest)
        #expect(loaded.manifest.files.map(\.relativePath) == ["metadata/general.json", "rules.bin"])
        #expect(loaded.directoryURL.lastPathComponent == "generation-1")
    }
}

@Test("非法路径无法逃出运行配置目录")
func rejectPathTraversal() throws {
    try withTemporaryDirectory { rootURL in
        let store = RuntimeBundleStore(rootURL: rootURL)
        #expect(throws: RuntimeBundleStoreError.invalidRelativePath("../secret")) {
            try store.commit(
                generation: "generation-1",
                payloads: [RuntimeBundlePayload(relativePath: "../secret", data: Data())]
            )
        }
    }
}

@Test("文件被篡改后摘要校验失败")
func rejectTamperedPayload() throws {
    try withTemporaryDirectory { rootURL in
        let store = RuntimeBundleStore(rootURL: rootURL)
        try store.commit(
            generation: "generation-1",
            payloads: [RuntimeBundlePayload(relativePath: "rules.bin", data: Data([1, 2, 3]))]
        )
        try Data([9, 9, 9]).write(
            to: rootURL.appendingPathComponent("generation-1/rules.bin")
        )

        #expect(throws: RuntimeBundleStoreError.fileDigestMismatch("rules.bin")) {
            try store.loadCurrent()
        }
    }
}

@Test("运行目录裁剪会始终保留当前代次")
func pruneOldRuntimeBundles() throws {
    try withTemporaryDirectory { rootURL in
        let store = RuntimeBundleStore(rootURL: rootURL)
        for generation in 1 ... 4 {
            try store.commit(
                generation: "generation-\(generation)",
                payloads: [RuntimeBundlePayload(relativePath: "canonical.json", data: Data("{}".utf8))]
            )
        }

        try store.prune(keepingNewest: 2)

        let directories = try FileManager.default.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey]
        ).filter { try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true }
        #expect(directories.count == 2)
        #expect(directories.contains { $0.lastPathComponent == "generation-4" })
    }
}

@Test("运行配置可以在已校验代次之间回滚")
func activatePreviousRuntimeBundle() throws {
    try withTemporaryDirectory { rootURL in
        let store = RuntimeBundleStore(rootURL: rootURL)
        try store.commit(
            generation: "generation-1",
            payloads: [RuntimeBundlePayload(relativePath: "canonical.json", data: Data("{\"mode\":\"rule\"}".utf8))]
        )
        try store.commit(
            generation: "generation-2",
            payloads: [RuntimeBundlePayload(relativePath: "canonical.json", data: Data("{\"mode\":\"global\"}".utf8))]
        )

        try store.activate(generation: "generation-1")

        #expect(try store.loadCurrent().manifest.generation == "generation-1")
        #expect(throws: CocoaError.self) {
            try store.activate(generation: "generation-missing")
        }
    }
}

@Test("旧 schema 的运行包会触发主进程重新编译")
func rejectLegacyRuntimeBundleSchema() throws {
    try withTemporaryDirectory { rootURL in
        let generation = "legacy-generation"
        let directoryURL = rootURL.appendingPathComponent(generation, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        let manifest = RuntimeBundleManifest(
            schemaVersion: 1,
            generation: generation,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            files: []
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(
            to: directoryURL.appendingPathComponent(RuntimeBundleStore.manifestFilename)
        )
        try Data(generation.utf8).write(
            to: rootURL.appendingPathComponent(RuntimeBundleStore.currentPointerFilename)
        )

        #expect(throws: RuntimeBundleStoreError.unsupportedSchema(1)) {
            try RuntimeBundleStore(rootURL: rootURL).loadCurrent()
        }
    }
}

private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ios-clash-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}
