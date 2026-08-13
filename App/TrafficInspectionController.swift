import Foundation
import Observation
import TrafficInspectionCore

@MainActor
@Observable
final class TrafficInspectionController {
    private(set) var policy = TrafficInspectionPolicy.disabled
    private(set) var rewriteGroups: [TrafficRewriteGroup] = []
    private(set) var authority: TrafficInspectionAuthority?
    private(set) var mobileConfigurationURL: URL?
    private(set) var sessions = TrafficInspectionSessionsPage(total: 0, offset: 0, sessions: [])
    private(set) var isLoading = false
    private(set) var lastError: String?

    private var store: TrafficInspectionStore?
    private var sessionStore: TrafficInspectionSessionStore?

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let store = try configureStoreIfNeeded()
            policy = try await store.loadPolicy()
            rewriteGroups = try await store.loadRewriteGroups()
            authority = try await store.loadAuthority()
            try await refreshMobileConfiguration(using: store)
            try loadSessions()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func savePolicy(_ value: TrafficInspectionPolicy) async -> Bool {
        do {
            let store = try configureStoreIfNeeded()
            try await store.savePolicy(value)
            policy = try await store.loadPolicy()
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func saveRewriteGroup(
        id: String?,
        name: String,
        source: String,
        enabled: Bool
    ) async -> Bool {
        do {
            let store = try configureStoreIfNeeded()
            let groupID = id ?? UUID().uuidString.lowercased()
            let compilation = SurgeModuleCompiler.compile(source, groupID: groupID)
            let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? compilation.name
                : name.trimmingCharacters(in: .whitespacesAndNewlines)
            let group = TrafficRewriteGroup(
                id: groupID,
                name: resolvedName,
                summary: compilation.summary,
                enabled: enabled && !compilation.diagnostics.contains { $0.severity == .error },
                source: source,
                includedDomains: compilation.includedDomains,
                excludedDomains: compilation.excludedDomains,
                rules: compilation.rules,
                diagnostics: compilation.diagnostics
            )
            if enabled, !group.includedDomains.isEmpty, authority == nil {
                lastError = "该重写组包含 HTTPS 范围，请先在“解密”页生成并安装本机 CA。"
                return false
            }
            if let index = rewriteGroups.firstIndex(where: { $0.id == groupID }) {
                rewriteGroups[index] = group
            } else {
                rewriteGroups.append(group)
            }
            try await store.saveRewriteGroups(rewriteGroups)
            lastError = compilation.diagnostics.contains { $0.severity == .error }
                ? "重写组含编译错误，已保存但保持关闭。"
                : nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func setRewriteGroupEnabled(id: String, enabled: Bool) async -> Bool {
        guard let index = rewriteGroups.firstIndex(where: { $0.id == id }) else { return false }
        if enabled, !rewriteGroups[index].canEnable {
            lastError = "该重写组没有可运行规则，或仍含编译错误。"
            return false
        }
        if enabled, !rewriteGroups[index].includedDomains.isEmpty, authority == nil {
            lastError = "该重写组包含 HTTPS 范围，请先在“解密”页生成并安装本机 CA。"
            return false
        }
        let previous = rewriteGroups[index].enabled
        rewriteGroups[index].enabled = enabled
        do {
            try await configureStoreIfNeeded().saveRewriteGroups(rewriteGroups)
            lastError = nil
            return true
        } catch {
            rewriteGroups[index].enabled = previous
            lastError = error.localizedDescription
            return false
        }
    }

    func deleteRewriteGroup(id: String) async -> Bool {
        let previous = rewriteGroups
        rewriteGroups.removeAll { $0.id == id }
        do {
            try await configureStoreIfNeeded().saveRewriteGroups(rewriteGroups)
            lastError = nil
            return true
        } catch {
            rewriteGroups = previous
            lastError = error.localizedDescription
            return false
        }
    }

    func moveRewriteGroups(fromOffsets: IndexSet, toOffset: Int) async -> Bool {
        let previous = rewriteGroups
        let moving = fromOffsets.sorted().map { rewriteGroups[$0] }
        rewriteGroups = rewriteGroups.enumerated()
            .filter { !fromOffsets.contains($0.offset) }
            .map(\.element)
        let removedBeforeDestination = fromOffsets.filter { $0 < toOffset }.count
        let destination = min(max(toOffset - removedBeforeDestination, 0), rewriteGroups.count)
        rewriteGroups.insert(contentsOf: moving, at: destination)
        do {
            try await configureStoreIfNeeded().saveRewriteGroups(rewriteGroups)
            lastError = nil
            return true
        } catch {
            rewriteGroups = previous
            lastError = error.localizedDescription
            return false
        }
    }

    func generateAuthority() async -> Bool {
        do {
            let store = try configureStoreIfNeeded()
            if authority != nil, policy.enabled {
                var disabledPolicy = policy
                disabledPolicy.enabled = false
                try await store.savePolicy(disabledPolicy)
                policy = disabledPolicy
            }
            authority = try await store.generateAuthority()
            try await refreshMobileConfiguration(using: store)
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func deleteAuthority() async {
        do {
            let store = try configureStoreIfNeeded()
            var disabledPolicy = policy
            disabledPolicy.enabled = false
            try await store.savePolicy(disabledPolicy)
            try await store.deleteAuthority()
            rewriteGroups = try await store.loadRewriteGroups()
            for index in rewriteGroups.indices where !rewriteGroups[index].includedDomains.isEmpty {
                rewriteGroups[index].enabled = false
            }
            try await store.saveRewriteGroups(rewriteGroups)
            policy = disabledPolicy
            authority = nil
            if let mobileConfigurationURL {
                try? FileManager.default.removeItem(at: mobileConfigurationURL)
            }
            mobileConfigurationURL = nil
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func clearSessions() async {
        do {
            try await configureStoreIfNeeded().clearSessions()
            sessions = TrafficInspectionSessionsPage(total: 0, offset: 0, sessions: [])
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func loadSessions(offset: Int = 0) throws {
        guard let sessionStore else {
            throw TrafficInspectionControllerError.storeUnavailable
        }
        sessions = try sessionStore.page(offset: offset, limit: 100)
    }

    func bodyPreview(relativePath: String) throws -> String {
        guard let sessionStore else {
            throw TrafficInspectionControllerError.storeUnavailable
        }
        let data = try sessionStore.bodyData(relativePath: relativePath)
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "二进制正文（\(data.count) 字节）"
    }

    private func configureStoreIfNeeded() throws -> TrafficInspectionStore {
        if let store { return store }
        let appGroupIdentifier = try requiredInfoValue(forKey: "AppGroupIdentifier")
        let keychainAccessGroup = try requiredInfoValue(forKey: "KeychainAccessGroup")
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) else {
            throw TrafficInspectionControllerError.appGroupUnavailable(appGroupIdentifier)
        }
        let store = TrafficInspectionStore(
            appGroupContainerURL: containerURL,
            accessGroup: keychainAccessGroup
        )
        self.store = store
        sessionStore = TrafficInspectionSessionStore(
            directoryURL: containerURL
                .appendingPathComponent(TrafficInspectionStore.directoryName, isDirectory: true)
                .appendingPathComponent("Sessions", isDirectory: true)
        )
        return store
    }

    private func refreshMobileConfiguration(using store: TrafficInspectionStore) async throws {
        guard authority != nil else {
            mobileConfigurationURL = nil
            return
        }
        let data = try await store.mobileConfigurationData()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ios-momo-profile", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("ios-momo-ca.mobileconfig")
        try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        mobileConfigurationURL = url
    }

    private func requiredInfoValue(forKey key: String) throws -> String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty,
              !value.hasPrefix("$(")
        else {
            throw TrafficInspectionControllerError.missingInfoValue(key)
        }
        return value
    }
}

private enum TrafficInspectionControllerError: LocalizedError {
    case appGroupUnavailable(String)
    case missingInfoValue(String)
    case storeUnavailable

    var errorDescription: String? {
        switch self {
        case let .appGroupUnavailable(identifier):
            "无法访问 App Group 容器：\(identifier)"
        case let .missingInfoValue(key):
            "应用缺少有效配置：\(key)"
        case .storeUnavailable:
            "流量检查存储尚未载入。"
        }
    }
}
