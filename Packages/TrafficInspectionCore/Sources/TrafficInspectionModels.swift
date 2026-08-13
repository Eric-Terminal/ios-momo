import Foundation

public struct TrafficInspectionPolicy: Codable, Equatable, Sendable {
    public static let disabled = TrafficInspectionPolicy()

    public var enabled: Bool
    public var includedDomains: [String]
    public var excludedDomains: [String]
    public var captureBodies: Bool
    public var blockQUIC: Bool
    public var maximumBodyBytes: Int
    public var maximumStorageBytes: Int

    public init(
        enabled: Bool = false,
        includedDomains: [String] = [],
        excludedDomains: [String] = [],
        captureBodies: Bool = false,
        blockQUIC: Bool = true,
        maximumBodyBytes: Int = 256 * 1_024,
        maximumStorageBytes: Int = 32 * 1_048_576
    ) {
        self.enabled = enabled
        self.includedDomains = Self.normalizedPatterns(includedDomains)
        self.excludedDomains = Self.normalizedPatterns(excludedDomains)
        self.captureBodies = captureBodies
        self.blockQUIC = blockQUIC
        self.maximumBodyBytes = min(max(maximumBodyBytes, 0), 1_048_576)
        self.maximumStorageBytes = min(
            max(maximumStorageBytes, 1_048_576),
            128 * 1_048_576
        )
    }

    public func matches(host: String) -> Bool {
        guard enabled else { return false }
        let normalizedHost = Self.normalizedHost(host)
        guard !normalizedHost.isEmpty else { return false }
        if excludedDomains.contains(where: { Self.matches(normalizedHost, pattern: $0) }) {
            return false
        }
        return includedDomains.contains(where: { Self.matches(normalizedHost, pattern: $0) })
    }

    private static func normalizedPatterns(_ patterns: [String]) -> [String] {
        var seen = Set<String>()
        return patterns.compactMap { value in
            var pattern = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while pattern.hasSuffix(".") {
                pattern.removeLast()
            }
            guard !pattern.isEmpty, seen.insert(pattern).inserted else { return nil }
            return pattern
        }
    }

    private static func normalizedHost(_ host: String) -> String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    private static func matches(_ host: String, pattern: String) -> Bool {
        if pattern == "*" { return true }
        if pattern.hasPrefix("*.") {
            let suffix = String(pattern.dropFirst(2))
            return host.hasSuffix(".\(suffix)")
        }
        if pattern.hasPrefix(".") {
            let suffix = String(pattern.dropFirst())
            return host == suffix || host.hasSuffix(".\(suffix)")
        }
        return host == pattern
    }
}

public struct TrafficInspectionAuthority: Codable, Equatable, Sendable {
    public let commonName: String
    public let certificateDER: Data
    public let fingerprintSHA256: String
    public let createdAt: Date
    public let expiresAt: Date

    public init(
        commonName: String,
        certificateDER: Data,
        fingerprintSHA256: String,
        createdAt: Date,
        expiresAt: Date
    ) {
        self.commonName = commonName
        self.certificateDER = certificateDER
        self.fingerprintSHA256 = fingerprintSHA256
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

public struct TrafficInspectionRuntimeConfiguration: Codable, Equatable, Sendable {
    public let policy: TrafficInspectionPolicy
    public let caCertificateDER: Data?
    public let caPrivateKeyDER: Data?
    public let storageDirectory: String

    public init(
        policy: TrafficInspectionPolicy,
        caCertificateDER: Data?,
        caPrivateKeyDER: Data?,
        storageDirectory: String
    ) {
        self.policy = policy
        self.caCertificateDER = caCertificateDER
        self.caPrivateKeyDER = caPrivateKeyDER
        self.storageDirectory = storageDirectory
    }
}

public struct TrafficInspectionSession: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let startedAt: Date
    public let completedAt: Date
    public let method: String
    public let scheme: String
    public let host: String
    public let path: String
    public let statusCode: Int?
    public let protocolName: String
    public let requestBytes: Int64
    public let responseBytes: Int64
    public let durationMilliseconds: Int64
    public let error: String?
    public let requestHeaders: [String: [String]]?
    public let responseHeaders: [String: [String]]?
    public let requestBodyFile: String?
    public let responseBodyFile: String?
    public let requestBodyTruncated: Bool
    public let responseBodyTruncated: Bool

    enum CodingKeys: String, CodingKey {
        case id, startedAt, completedAt, method, scheme, host, path, statusCode
        case protocolName = "protocol"
        case requestBytes, responseBytes, durationMilliseconds, error
        case requestHeaders, responseHeaders, requestBodyFile, responseBodyFile
        case requestBodyTruncated, responseBodyTruncated
    }
}

public struct TrafficInspectionSessionsPage: Codable, Equatable, Sendable {
    public let total: Int
    public let offset: Int
    public let sessions: [TrafficInspectionSession]

    public init(total: Int, offset: Int, sessions: [TrafficInspectionSession]) {
        self.total = total
        self.offset = offset
        self.sessions = sessions
    }
}

public struct TrafficInspectionStatus: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let pressureLevel: Int
    public let activeSessions: Int
    public let capturedSessions: Int
    public let bodyCaptureEnabled: Bool

    public init(
        enabled: Bool,
        pressureLevel: Int,
        activeSessions: Int,
        capturedSessions: Int,
        bodyCaptureEnabled: Bool
    ) {
        self.enabled = enabled
        self.pressureLevel = pressureLevel
        self.activeSessions = activeSessions
        self.capturedSessions = capturedSessions
        self.bodyCaptureEnabled = bodyCaptureEnabled
    }
}
