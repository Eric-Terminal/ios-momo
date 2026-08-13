import CryptoKit
import Darwin
import Foundation

public struct RuntimeBundleStore: Sendable {
    public static let manifestFilename = "manifest.json"
    public static let currentPointerFilename = "current"

    public let rootURL: URL

    public init(rootURL: URL) {
        self.rootURL = rootURL
    }

    @discardableResult
    public func commit(
        generation: String,
        payloads: [RuntimeBundlePayload],
        createdAt: Date = Date()
    ) throws -> RuntimeBundleManifest {
        try Self.validateGeneration(generation)
        try validatePayloads(payloads)

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)

        let stagingURL = rootURL.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingURL, withIntermediateDirectories: false)
        var stagingNeedsRemoval = true
        defer {
            if stagingNeedsRemoval {
                try? fileManager.removeItem(at: stagingURL)
            }
        }

        let files = try payloads
            .sorted { $0.relativePath < $1.relativePath }
            .map { payload in
                let destination = stagingURL.appendingPathComponent(payload.relativePath, isDirectory: false)
                try fileManager.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try Self.writeAndSynchronize(payload.data, to: destination)
                return RuntimeBundleFile(
                    relativePath: payload.relativePath,
                    byteCount: payload.data.count,
                    sha256: Self.sha256(payload.data)
                )
            }

        let manifest = RuntimeBundleManifest(
            generation: generation,
            createdAt: createdAt,
            files: files
        )
        let manifestData = try Self.makeEncoder().encode(manifest)
        try Self.writeAndSynchronize(
            manifestData,
            to: stagingURL.appendingPathComponent(Self.manifestFilename)
        )
        try Self.synchronizeDirectory(stagingURL)

        let finalURL = rootURL.appendingPathComponent(generation, isDirectory: true)
        guard !fileManager.fileExists(atPath: finalURL.path) else {
            throw RuntimeBundleStoreError.generationAlreadyExists(generation)
        }
        try fileManager.moveItem(at: stagingURL, to: finalURL)
        stagingNeedsRemoval = false
        try Self.synchronizeDirectory(rootURL)

        // current 是唯一提交点；目录先完整落盘，扩展不会观察到半份运行配置。
        let pointerData = Data(generation.utf8)
        let pointerURL = rootURL.appendingPathComponent(Self.currentPointerFilename)
        try pointerData.write(to: pointerURL, options: .atomic)
        try Self.synchronizeFile(pointerURL)
        try Self.synchronizeDirectory(rootURL)
        return manifest
    }

    public func loadCurrent() throws -> LoadedRuntimeBundle {
        let pointerURL = rootURL.appendingPathComponent(Self.currentPointerFilename)
        guard FileManager.default.fileExists(atPath: pointerURL.path) else {
            throw RuntimeBundleStoreError.currentGenerationMissing
        }

        let generation = try String(contentsOf: pointerURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return try load(generation: generation)
    }

    public func load(generation: String) throws -> LoadedRuntimeBundle {
        try Self.validateGeneration(generation)

        let directoryURL = rootURL.appendingPathComponent(generation, isDirectory: true)
        let manifestURL = directoryURL.appendingPathComponent(Self.manifestFilename)
        let manifest = try Self.makeDecoder().decode(
            RuntimeBundleManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        guard manifest.schemaVersion == RuntimeBundleManifest.currentSchemaVersion else {
            throw RuntimeBundleStoreError.unsupportedSchema(manifest.schemaVersion)
        }
        guard manifest.generation == generation else {
            throw RuntimeBundleStoreError.manifestGenerationMismatch(
                expected: generation,
                actual: manifest.generation
            )
        }

        for file in manifest.files {
            try Self.validateRelativePath(file.relativePath)
            let fileURL = directoryURL.appendingPathComponent(file.relativePath, isDirectory: false)
            let (byteCount, digest) = try Self.hashFile(fileURL)
            guard byteCount == file.byteCount else {
                throw RuntimeBundleStoreError.fileSizeMismatch(file.relativePath)
            }
            guard digest == file.sha256 else {
                throw RuntimeBundleStoreError.fileDigestMismatch(file.relativePath)
            }
        }
        return LoadedRuntimeBundle(directoryURL: directoryURL, manifest: manifest)
    }

    public func activate(generation: String) throws {
        _ = try load(generation: generation)
        let pointerURL = rootURL.appendingPathComponent(Self.currentPointerFilename)
        try Data(generation.utf8).write(to: pointerURL, options: .atomic)
        try Self.synchronizeFile(pointerURL)
        try Self.synchronizeDirectory(rootURL)
    }

    public func prune(keepingNewest maximumCount: Int) throws {
        precondition(maximumCount > 0)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: rootURL.path) else {
            return
        }
        let currentGeneration = try? String(
            contentsOf: rootURL.appendingPathComponent(Self.currentPointerFilename),
            encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let directories = try fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).compactMap { url -> (URL, Date)? in
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            guard values.isDirectory == true else {
                return nil
            }
            return (url, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }

        let retained = Set(
            directories.prefix(maximumCount).map { $0.0.lastPathComponent }
                + [currentGeneration].compactMap { $0 }
        )
        for (directory, _) in directories where !retained.contains(directory.lastPathComponent) {
            try fileManager.removeItem(at: directory)
        }
    }

    private func validatePayloads(_ payloads: [RuntimeBundlePayload]) throws {
        var paths = Set<String>()
        for payload in payloads {
            try Self.validateRelativePath(payload.relativePath)
            guard payload.relativePath != Self.manifestFilename else {
                throw RuntimeBundleStoreError.reservedRelativePath(payload.relativePath)
            }
            guard paths.insert(payload.relativePath).inserted else {
                throw RuntimeBundleStoreError.duplicateRelativePath(payload.relativePath)
            }
        }
    }

    private static func validateGeneration(_ generation: String) throws {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard
            !generation.isEmpty,
            generation.count <= 64,
            generation.unicodeScalars.allSatisfy(allowed.contains)
        else {
            throw RuntimeBundleStoreError.invalidGeneration(generation)
        }
    }

    private static func validateRelativePath(_ path: String) throws {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard
            !path.isEmpty,
            !path.hasPrefix("/"),
            !path.contains("\\"),
            components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else {
            throw RuntimeBundleStoreError.invalidRelativePath(path)
        }
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func hashFile(_ url: URL) throws -> (Int, String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        var byteCount = 0
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            byteCount += chunk.count
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (byteCount, digest)
    }

    private static func writeAndSynchronize(_ data: Data, to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw RuntimeBundleStoreError.cannotCreateFile(url.path)
        }
        let handle = try FileHandle(forWritingTo: url)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
    }

    private static func synchronizeFile(_ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    private static func synchronizeDirectory(_ url: URL) throws {
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY) } ?? -1
        }
        guard descriptor >= 0 else {
            throw RuntimeBundleStoreError.cannotSynchronizeDirectory(url.path)
        }
        defer { Darwin.close(descriptor) }
        guard Darwin.fsync(descriptor) == 0 else {
            throw RuntimeBundleStoreError.cannotSynchronizeDirectory(url.path)
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

public enum RuntimeBundleStoreError: LocalizedError, Equatable {
    case invalidGeneration(String)
    case invalidRelativePath(String)
    case reservedRelativePath(String)
    case duplicateRelativePath(String)
    case generationAlreadyExists(String)
    case currentGenerationMissing
    case unsupportedSchema(Int)
    case manifestGenerationMismatch(expected: String, actual: String)
    case fileSizeMismatch(String)
    case fileDigestMismatch(String)
    case cannotCreateFile(String)
    case cannotSynchronizeDirectory(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidGeneration(value): "无效的运行配置代次：\(value)"
        case let .invalidRelativePath(path): "运行配置包含非法相对路径：\(path)"
        case let .reservedRelativePath(path): "运行配置占用了保留路径：\(path)"
        case let .duplicateRelativePath(path): "运行配置包含重复路径：\(path)"
        case let .generationAlreadyExists(value): "运行配置代次已经存在：\(value)"
        case .currentGenerationMissing: "尚未提交当前运行配置。"
        case let .unsupportedSchema(version): "不支持运行配置格式版本：\(version)"
        case let .manifestGenerationMismatch(expected, actual):
            "运行配置代次不一致，期望 \(expected)，实际 \(actual)。"
        case let .fileSizeMismatch(path): "运行配置文件大小校验失败：\(path)"
        case let .fileDigestMismatch(path): "运行配置文件摘要校验失败：\(path)"
        case let .cannotCreateFile(path): "无法创建运行配置文件：\(path)"
        case let .cannotSynchronizeDirectory(path): "无法同步运行配置目录：\(path)"
        }
    }
}
