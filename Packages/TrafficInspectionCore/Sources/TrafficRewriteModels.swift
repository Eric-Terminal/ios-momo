import Foundation

public struct TrafficRewriteGroup: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var summary: String
    public var enabled: Bool
    public var source: String
    public var includedDomains: [String]
    public var excludedDomains: [String]
    public var rules: [TrafficRewriteRule]
    public var diagnostics: [TrafficRewriteDiagnostic]
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        summary: String = "",
        enabled: Bool = false,
        source: String,
        includedDomains: [String] = [],
        excludedDomains: [String] = [],
        rules: [TrafficRewriteRule] = [],
        diagnostics: [TrafficRewriteDiagnostic] = [],
        updatedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.enabled = enabled
        self.source = source
        self.includedDomains = includedDomains
        self.excludedDomains = excludedDomains
        self.rules = rules
        self.diagnostics = diagnostics
        self.updatedAt = updatedAt
    }

    public var canEnable: Bool {
        !rules.isEmpty && !diagnostics.contains { $0.severity == .error }
    }

    public var containsScripts: Bool {
        rules.contains { $0.kind == .requestScript || $0.kind == .responseScript }
    }

    public var runtimeGroup: TrafficRewriteRuntimeGroup {
        TrafficRewriteRuntimeGroup(
            id: id,
            name: name,
            enabled: enabled && canEnable,
            includedDomains: includedDomains,
            excludedDomains: excludedDomains,
            rules: rules
        )
    }
}

public struct TrafficRewriteRuntimeConfiguration: Codable, Equatable, Sendable {
    public static let disabled = TrafficRewriteRuntimeConfiguration(groups: [])

    public let groups: [TrafficRewriteRuntimeGroup]
    public let maximumBodyBytes: Int
    public let totalBufferBytes: Int
    public let scriptTimeoutMilliseconds: Int

    public init(
        groups: [TrafficRewriteRuntimeGroup],
        maximumBodyBytes: Int = 128 * 1_024,
        totalBufferBytes: Int = 2 * 1_048_576,
        scriptTimeoutMilliseconds: Int = 100
    ) {
        self.groups = groups
        self.maximumBodyBytes = min(max(maximumBodyBytes, 1_024), 1_048_576)
        self.totalBufferBytes = min(max(totalBufferBytes, 128 * 1_024), 4 * 1_048_576)
        self.scriptTimeoutMilliseconds = min(max(scriptTimeoutMilliseconds, 10), 1_000)
    }

    public var enabled: Bool {
        groups.contains { $0.enabled && $0.rules.contains(where: \.enabled) }
    }

    public var requiresCertificateAuthority: Bool {
        groups.contains { $0.enabled && !$0.includedDomains.isEmpty }
    }
}

public struct TrafficRewriteRuntimeGroup: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let enabled: Bool
    public let includedDomains: [String]
    public let excludedDomains: [String]
    public let rules: [TrafficRewriteRule]

    public init(
        id: String,
        name: String,
        enabled: Bool,
        includedDomains: [String],
        excludedDomains: [String],
        rules: [TrafficRewriteRule]
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.includedDomains = includedDomains
        self.excludedDomains = excludedDomains
        self.rules = rules
    }
}

public enum TrafficRewriteRuleKind: String, Codable, CaseIterable, Sendable {
    case url
    case requestHeader
    case responseHeader
    case requestBody
    case responseBody
    case mock
    case requestScript
    case responseScript
}

public struct TrafficRewriteRule: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let enabled: Bool
    public let kind: TrafficRewriteRuleKind
    public let urlPattern: String
    public let operation: String?
    public let target: String?
    public let value: String?
    public let replacement: String?
    public let replacements: [TrafficRewriteReplacement]
    public let statusCode: Int?
    public let headers: [String: String]
    public let bodyBase64: String?
    public let script: String?
    public let requiresBody: Bool
    public let maximumBodyBytes: Int
    public let argument: String?

    public init(
        id: String,
        name: String,
        enabled: Bool = true,
        kind: TrafficRewriteRuleKind,
        urlPattern: String,
        operation: String? = nil,
        target: String? = nil,
        value: String? = nil,
        replacement: String? = nil,
        replacements: [TrafficRewriteReplacement] = [],
        statusCode: Int? = nil,
        headers: [String: String] = [:],
        bodyBase64: String? = nil,
        script: String? = nil,
        requiresBody: Bool = false,
        maximumBodyBytes: Int = 128 * 1_024,
        argument: String? = nil
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.kind = kind
        self.urlPattern = urlPattern
        self.operation = operation
        self.target = target
        self.value = value
        self.replacement = replacement
        self.replacements = replacements
        self.statusCode = statusCode
        self.headers = headers
        self.bodyBase64 = bodyBase64
        self.script = script
        self.requiresBody = requiresBody
        self.maximumBodyBytes = min(max(maximumBodyBytes, 1_024), 1_048_576)
        self.argument = argument
    }
}

public struct TrafficRewriteReplacement: Codable, Equatable, Sendable {
    public let pattern: String
    public let replacement: String

    public init(pattern: String, replacement: String) {
        self.pattern = pattern
        self.replacement = replacement
    }
}

public struct TrafficRewriteDiagnostic: Codable, Equatable, Identifiable, Sendable {
    public enum Severity: String, Codable, Sendable {
        case warning
        case error
    }

    public var id: String { "\(line):\(severity.rawValue):\(message)" }
    public let line: Int
    public let severity: Severity
    public let message: String

    public init(line: Int, severity: Severity, message: String) {
        self.line = line
        self.severity = severity
        self.message = message
    }
}

public struct TrafficRewriteCompilation: Equatable, Sendable {
    public let name: String
    public let summary: String
    public let includedDomains: [String]
    public let excludedDomains: [String]
    public let rules: [TrafficRewriteRule]
    public let diagnostics: [TrafficRewriteDiagnostic]

    public init(
        name: String,
        summary: String,
        includedDomains: [String],
        excludedDomains: [String],
        rules: [TrafficRewriteRule],
        diagnostics: [TrafficRewriteDiagnostic]
    ) {
        self.name = name
        self.summary = summary
        self.includedDomains = includedDomains
        self.excludedDomains = excludedDomains
        self.rules = rules
        self.diagnostics = diagnostics
    }
}
