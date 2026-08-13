import Foundation

public struct RuntimeBundlePayload: Sendable {
    public let relativePath: String
    public let data: Data

    public init(relativePath: String, data: Data) {
        self.relativePath = relativePath
        self.data = data
    }
}

public struct RuntimeBundleFile: Codable, Equatable, Sendable {
    public let relativePath: String
    public let byteCount: Int
    public let sha256: String

    public init(relativePath: String, byteCount: Int, sha256: String) {
        self.relativePath = relativePath
        self.byteCount = byteCount
        self.sha256 = sha256
    }
}

public struct RuntimeBundleManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public let schemaVersion: Int
    public let generation: String
    public let createdAt: Date
    public let files: [RuntimeBundleFile]

    public init(
        schemaVersion: Int = currentSchemaVersion,
        generation: String,
        createdAt: Date,
        files: [RuntimeBundleFile]
    ) {
        self.schemaVersion = schemaVersion
        self.generation = generation
        self.createdAt = createdAt
        self.files = files
    }
}

public struct LoadedRuntimeBundle: Equatable, Sendable {
    public let directoryURL: URL
    public let manifest: RuntimeBundleManifest

    public init(directoryURL: URL, manifest: RuntimeBundleManifest) {
        self.directoryURL = directoryURL
        self.manifest = manifest
    }
}
