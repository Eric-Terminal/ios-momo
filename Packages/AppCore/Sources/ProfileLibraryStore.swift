import Foundation

public struct ConfigurationProfile: Codable, Equatable, Identifiable, Sendable {
    public enum SourceKind: String, Codable, Sendable {
        case builtIn
        case localFile
        case clipboard
        case remote
    }

    public let id: UUID
    public var name: String
    public var sourceKind: SourceKind
    public var mergeYAML: String
    public var script: String
    public var updatedAt: Date
    public var entityTag: String?
    public var lastModified: String?
    public var lastRefreshedAt: Date?
    public var refreshIntervalMinutes: Int?

    public init(
        id: UUID = UUID(),
        name: String,
        sourceKind: SourceKind,
        mergeYAML: String = "",
        script: String = "",
        updatedAt: Date = Date(),
        entityTag: String? = nil,
        lastModified: String? = nil,
        lastRefreshedAt: Date? = nil,
        refreshIntervalMinutes: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.sourceKind = sourceKind
        self.mergeYAML = mergeYAML
        self.script = script
        self.updatedAt = updatedAt
        self.entityTag = entityTag
        self.lastModified = lastModified
        self.lastRefreshedAt = lastRefreshedAt
        self.refreshIntervalMinutes = refreshIntervalMinutes
    }

    public func needsRefresh(at date: Date = Date()) -> Bool {
        guard sourceKind == .remote,
              let refreshIntervalMinutes,
              refreshIntervalMinutes > 0
        else {
            return false
        }
        guard let lastRefreshedAt else { return true }
        return date.timeIntervalSince(lastRefreshedAt) >= Double(refreshIntervalMinutes * 60)
    }

    public var nextRefreshDate: Date? {
        guard sourceKind == .remote,
              let refreshIntervalMinutes,
              refreshIntervalMinutes > 0
        else {
            return nil
        }
        return lastRefreshedAt?.addingTimeInterval(Double(refreshIntervalMinutes * 60))
            ?? .distantPast
    }
}

public struct ProfileLibraryStore: Sendable {
    public static let indexFilename = "profiles.json"

    public let rootURL: URL

    public init(rootURL: URL) {
        self.rootURL = rootURL
    }

    public func loadProfiles() throws -> [ConfigurationProfile] {
        let indexURL = rootURL.appendingPathComponent(Self.indexFilename)
        guard FileManager.default.fileExists(atPath: indexURL.path) else {
            return []
        }
        return try Self.makeDecoder().decode(
            [ConfigurationProfile].self,
            from: Data(contentsOf: indexURL)
        )
    }

    public func saveProfile(_ profile: ConfigurationProfile, sourceYAML: String) throws {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        var profiles = try loadProfiles()
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        try Data(sourceYAML.utf8).write(to: sourceURL(for: profile.id), options: .atomic)
        try Self.makeEncoder().encode(profiles).write(
            to: rootURL.appendingPathComponent(Self.indexFilename),
            options: .atomic
        )
    }

    public func loadSource(profileID: UUID) throws -> String {
        try String(contentsOf: sourceURL(for: profileID), encoding: .utf8)
    }

    public func deleteProfile(profileID: UUID) throws {
        var profiles = try loadProfiles()
        profiles.removeAll { $0.id == profileID }
        try Self.makeEncoder().encode(profiles).write(
            to: rootURL.appendingPathComponent(Self.indexFilename),
            options: .atomic
        )
        let sourceURL = sourceURL(for: profileID)
        if FileManager.default.fileExists(atPath: sourceURL.path) {
            try FileManager.default.removeItem(at: sourceURL)
        }
    }

    private func sourceURL(for profileID: UUID) -> URL {
        rootURL.appendingPathComponent("\(profileID.uuidString.lowercased()).yaml")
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
