import Foundation

public actor TrafficInspectionStore {
    public static let directoryName = "TrafficInspection"

    private let rootURL: URL
    private let accessGroup: String
    private let secrets: any TrafficInspectionSecretStore
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        appGroupContainerURL: URL,
        accessGroup: String,
        secrets: any TrafficInspectionSecretStore = KeychainTrafficInspectionSecretStore(),
        fileManager: FileManager = .default
    ) {
        rootURL = appGroupContainerURL.appendingPathComponent(Self.directoryName, isDirectory: true)
        self.accessGroup = accessGroup
        self.secrets = secrets
        self.fileManager = fileManager
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    public var sessionsDirectoryURL: URL {
        rootURL.appendingPathComponent("Sessions", isDirectory: true)
    }

    public func loadPolicy() throws -> TrafficInspectionPolicy {
        let url = rootURL.appendingPathComponent("policy.json")
        guard fileManager.fileExists(atPath: url.path) else { return .disabled }
        return try decoder.decode(TrafficInspectionPolicy.self, from: Data(contentsOf: url))
    }

    public func savePolicy(_ policy: TrafficInspectionPolicy) throws {
        try prepareDirectory()
        try encoder.encode(policy).write(
            to: rootURL.appendingPathComponent("policy.json"),
            options: [.atomic, .completeFileProtectionUnlessOpen]
        )
    }

    public func loadRewriteGroups() throws -> [TrafficRewriteGroup] {
        let url = rootURL.appendingPathComponent("rewrite-groups.json")
        guard fileManager.fileExists(atPath: url.path) else { return [] }
        return try decoder.decode([TrafficRewriteGroup].self, from: Data(contentsOf: url))
    }

    public func saveRewriteGroups(_ groups: [TrafficRewriteGroup]) throws {
        guard groups.count <= 64 else {
            throw TrafficInspectionStoreError.invalidRewriteGroups("重写组不能超过 64 个。")
        }
        var seen = Set<String>()
        var ruleCount = 0
        var scriptBytes = 0
        for group in groups {
            guard seen.insert(group.id).inserted else {
                throw TrafficInspectionStoreError.invalidRewriteGroups("重写组标识重复：\(group.id)")
            }
            guard group.source.lengthOfBytes(using: .utf8) <= SurgeModuleCompiler.maximumSourceBytes else {
                throw TrafficInspectionStoreError.invalidRewriteGroups("重写组“\(group.name)”超过源码上限。")
            }
            ruleCount += group.rules.count
            scriptBytes += group.rules.reduce(into: 0) { total, rule in
                total += rule.script?.lengthOfBytes(using: .utf8) ?? 0
            }
        }
        guard ruleCount <= SurgeModuleCompiler.maximumRules else {
            throw TrafficInspectionStoreError.invalidRewriteGroups("全部重写规则不能超过 512 条。")
        }
        guard scriptBytes <= 512 * 1_024 else {
            throw TrafficInspectionStoreError.invalidRewriteGroups("全部 JavaScript 不能超过 512 KiB。")
        }
        try prepareDirectory()
        let data = try encoder.encode(groups)
        guard data.count <= 2 * 1_048_576 else {
            throw TrafficInspectionStoreError.invalidRewriteGroups("重写组存储超过 2 MiB。")
        }
        try data.write(
            to: rootURL.appendingPathComponent("rewrite-groups.json"),
            options: [.atomic, .completeFileProtectionUnlessOpen]
        )
    }

    public func loadAuthority() throws -> TrafficInspectionAuthority? {
        let url = rootURL.appendingPathComponent("authority.json")
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try decoder.decode(TrafficInspectionAuthority.self, from: Data(contentsOf: url))
    }

    @discardableResult
    public func generateAuthority(
        commonName: String = "ios-momo 本机流量检查 CA"
    ) throws -> TrafficInspectionAuthority {
        let generated = try TrafficInspectionCertificateAuthority.generate(commonName: commonName)
        try secrets.savePrivateKey(generated.privateKeyDER, accessGroup: accessGroup)
        do {
            try prepareDirectory()
            try encoder.encode(generated.authority).write(
                to: rootURL.appendingPathComponent("authority.json"),
                options: [.atomic, .completeFileProtectionUnlessOpen]
            )
            try generated.authority.certificateDER.write(
                to: rootURL.appendingPathComponent("ios-momo-ca.cer"),
                options: [.atomic, .completeFileProtectionUnlessOpen]
            )
            return generated.authority
        } catch {
            try? secrets.deletePrivateKey(accessGroup: accessGroup)
            throw error
        }
    }

    public func deleteAuthority() throws {
        try secrets.deletePrivateKey(accessGroup: accessGroup)
        for name in ["authority.json", "ios-momo-ca.cer"] {
            let url = rootURL.appendingPathComponent(name)
            if fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
            }
        }
    }

    public func mobileConfigurationData() throws -> Data {
        guard let authority = try loadAuthority() else {
            throw TrafficInspectionStoreError.authorityMissing
        }
        return try TrafficInspectionMobileConfiguration.make(authority: authority)
    }

    public func runtimeConfigurationData() throws -> Data {
        let policy = try loadPolicy()
        let rewrite = TrafficRewriteRuntimeConfiguration(
            groups: try loadRewriteGroups().map(\.runtimeGroup)
        )
        let authority = try loadAuthority()
        let requiresAuthority = policy.enabled || rewrite.requiresCertificateAuthority
        let privateKey = requiresAuthority
            ? try secrets.loadPrivateKey(accessGroup: accessGroup)
            : nil
        if requiresAuthority, (authority == nil || privateKey == nil) {
            throw TrafficInspectionStoreError.authorityMissing
        }
        try prepareDirectory()
        try fileManager.createDirectory(
            at: sessionsDirectoryURL,
            withIntermediateDirectories: true
        )
        let configuration = TrafficInspectionRuntimeConfiguration(
            policy: policy,
            rewrite: rewrite,
            caCertificateDER: requiresAuthority ? authority?.certificateDER : nil,
            caPrivateKeyDER: privateKey,
            storageDirectory: sessionsDirectoryURL.path
        )
        return try encoder.encode(configuration)
    }

    public func clearSessions() throws {
        if fileManager.fileExists(atPath: sessionsDirectoryURL.path) {
            try fileManager.removeItem(at: sessionsDirectoryURL)
        }
        try fileManager.createDirectory(
            at: sessionsDirectoryURL,
            withIntermediateDirectories: true
        )
    }

    private func prepareDirectory() throws {
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }
}

public enum TrafficInspectionStoreError: LocalizedError {
    case authorityMissing
    case invalidRewriteGroups(String)

    public var errorDescription: String? {
        switch self {
        case .authorityMissing:
            "HTTPS 解密或 HTTPS 重写已启用，但本机 CA 或其共享钥匙串私钥不存在。"
        case let .invalidRewriteGroups(message):
            message
        }
    }
}
