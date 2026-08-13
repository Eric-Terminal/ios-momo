import AppCore
import Foundation
import Observation

@MainActor
@Observable
final class ConfigurationController {
    private(set) var profiles: [ConfigurationProfile] = []
    private(set) var selectedProfileID: UUID?
    private(set) var activeGeneration: String?
    private(set) var scriptLogs: [ConfigurationScriptLog] = []
    private(set) var isBusy = false
    private(set) var lastError: String?

    private var profileStore: ProfileLibraryStore?
    private var runtimeStore: RuntimeBundleStore?
    private var sharedDefaults: UserDefaults?

    var selectedProfile: ConfigurationProfile? {
        profiles.first { $0.id == selectedProfileID }
    }

    func load() async {
        isBusy = true
        defer { isBusy = false }
        do {
            try configureStoresIfNeeded()
            guard let profileStore, let runtimeStore else {
                return
            }
            var loadedProfiles = try profileStore.loadProfiles()
            if loadedProfiles.isEmpty {
                let builtIn = ConfigurationProfile(name: "本机直连", sourceKind: .builtIn)
                try profileStore.saveProfile(builtIn, sourceYAML: Self.builtInConfiguration)
                loadedProfiles = [builtIn]
            }
            profiles = loadedProfiles.sorted { $0.updatedAt > $1.updatedAt }
            let persistedID = sharedDefaults?.string(forKey: "selected-profile-id").flatMap(UUID.init)
            selectedProfileID = profiles.contains(where: { $0.id == persistedID })
                ? persistedID
                : profiles.first?.id

            if let current = try? runtimeStore.loadCurrent() {
                activeGeneration = current.manifest.generation
            } else {
                try await compileSelected()
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func select(_ profile: ConfigurationProfile) async {
        selectedProfileID = profile.id
        sharedDefaults?.set(profile.id.uuidString, forKey: "selected-profile-id")
        await recompileSelected()
    }

    func importFile(_ url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        do {
            let source = try String(contentsOf: url, encoding: .utf8)
            try await importSource(
                name: url.deletingPathExtension().lastPathComponent,
                sourceYAML: source,
                sourceKind: .localFile
            )
        } catch {
            lastError = error.localizedDescription
        }
    }

    func importText(name: String, sourceYAML: String) async {
        do {
            try await importSource(name: name, sourceYAML: sourceYAML, sourceKind: .clipboard)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func importRemote(name: String, urlString: String) async {
        isBusy = true
        defer { isBusy = false }
        do {
            guard let url = URL(string: urlString),
                  ["http", "https"].contains(url.scheme?.lowercased())
            else {
                throw ConfigurationControllerError.invalidSubscriptionURL
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  200 ..< 300 ~= httpResponse.statusCode
            else {
                throw ConfigurationControllerError.subscriptionResponseInvalid
            }
            guard data.count <= ConfigurationCompiler.maximumConfigurationBytes,
                  let source = String(data: data, encoding: .utf8)
            else {
                throw ConfigurationControllerError.subscriptionTooLarge
            }
            try await importSource(
                name: name.isEmpty ? (url.host ?? "远程配置") : name,
                sourceYAML: source,
                sourceKind: .remote
            )
        } catch {
            lastError = error.localizedDescription
        }
    }

    func updateEnhancements(profileID: UUID, mergeYAML: String, script: String) async {
        isBusy = true
        defer { isBusy = false }
        do {
            guard let profileStore,
                  let index = profiles.firstIndex(where: { $0.id == profileID })
            else {
                throw ConfigurationControllerError.profileMissing
            }
            let source = try profileStore.loadSource(profileID: profileID)
            profiles[index].mergeYAML = mergeYAML
            profiles[index].script = script
            profiles[index].updatedAt = Date()
            try profileStore.saveProfile(profiles[index], sourceYAML: source)
            if selectedProfileID == profileID {
                try await compileSelected()
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func delete(_ profile: ConfigurationProfile) async {
        guard profiles.count > 1 else {
            lastError = ConfigurationControllerError.cannotDeleteLastProfile.localizedDescription
            return
        }
        do {
            try profileStore?.deleteProfile(profileID: profile.id)
            profiles.removeAll { $0.id == profile.id }
            if selectedProfileID == profile.id, let replacement = profiles.first {
                await select(replacement)
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func recompileSelected() async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await compileSelected()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func importSource(
        name: String,
        sourceYAML: String,
        sourceKind: ConfigurationProfile.SourceKind
    ) async throws {
        isBusy = true
        defer { isBusy = false }
        try configureStoresIfNeeded()
        guard let profileStore else {
            throw ConfigurationControllerError.storageUnavailable
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = ConfigurationProfile(
            name: trimmedName.isEmpty ? "未命名配置" : trimmedName,
            sourceKind: sourceKind
        )
        _ = try ConfigurationCompiler().compile(
            sourceYAML: sourceYAML,
            profileName: profile.name
        )
        try profileStore.saveProfile(profile, sourceYAML: sourceYAML)
        profiles.insert(profile, at: 0)
        selectedProfileID = profile.id
        sharedDefaults?.set(profile.id.uuidString, forKey: "selected-profile-id")
        try await compileSelected()
        lastError = nil
    }

    private func compileSelected() async throws {
        guard let selectedProfile,
              let profileStore,
              let runtimeStore
        else {
            throw ConfigurationControllerError.profileMissing
        }
        let sourceYAML = try profileStore.loadSource(profileID: selectedProfile.id)
        let enhancement = ConfigurationEnhancement(
            name: selectedProfile.name,
            mergeYAML: selectedProfile.mergeYAML,
            script: selectedProfile.script
        )
        let compiled = try await Task.detached {
            try ConfigurationCompiler().compile(
                sourceYAML: sourceYAML,
                profileName: selectedProfile.name,
                enhancements: [enhancement]
            )
        }.value
        let generation = UUID().uuidString.lowercased()
        try await Task.detached {
            try runtimeStore.commit(
                generation: generation,
                payloads: [
                    RuntimeBundlePayload(
                        relativePath: "canonical.json",
                        data: compiled.canonicalJSON
                    ),
                ]
            )
            try runtimeStore.prune(keepingNewest: 3)
        }.value
        activeGeneration = generation
        scriptLogs = compiled.scriptLogs
    }

    private func configureStoresIfNeeded() throws {
        if profileStore != nil, runtimeStore != nil {
            return
        }
        let appGroupIdentifier = try requiredInfoValue(forKey: "AppGroupIdentifier")
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) else {
            throw ConfigurationControllerError.appGroupUnavailable(appGroupIdentifier)
        }
        profileStore = ProfileLibraryStore(
            rootURL: containerURL.appendingPathComponent("Profiles", isDirectory: true)
        )
        runtimeStore = RuntimeBundleStore(
            rootURL: containerURL.appendingPathComponent("Runtime", isDirectory: true)
        )
        sharedDefaults = UserDefaults(suiteName: appGroupIdentifier)
    }

    private func requiredInfoValue(forKey key: String) throws -> String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty,
              !value.hasPrefix("$(")
        else {
            throw ConfigurationControllerError.missingInfoValue(key)
        }
        return value
    }

    private static let builtInConfiguration = """
    mode: rule
    log-level: warning
    ipv6: true
    profile:
      store-selected: false
      store-fake-ip: false
    dns:
      enable: true
      ipv6: true
      enhanced-mode: redir-host
      nameserver:
        - 1.1.1.1
        - 2606:4700:4700::1111
    tun:
      enable: true
      stack: system
      dns-hijack:
        - any:53
    rules:
      - MATCH,DIRECT
    """
}

private enum ConfigurationControllerError: LocalizedError {
    case appGroupUnavailable(String)
    case cannotDeleteLastProfile
    case invalidSubscriptionURL
    case missingInfoValue(String)
    case profileMissing
    case storageUnavailable
    case subscriptionResponseInvalid
    case subscriptionTooLarge

    var errorDescription: String? {
        switch self {
        case let .appGroupUnavailable(identifier): "无法访问 App Group 容器：\(identifier)"
        case .cannotDeleteLastProfile: "至少需要保留一个配置。"
        case .invalidSubscriptionURL: "订阅地址必须是有效的 HTTP 或 HTTPS URL。"
        case let .missingInfoValue(key): "应用缺少有效配置：\(key)"
        case .profileMissing: "没有找到要编译的配置。"
        case .storageUnavailable: "配置存储尚未准备完成。"
        case .subscriptionResponseInvalid: "订阅服务器没有返回成功响应。"
        case .subscriptionTooLarge: "订阅配置超过 10 MiB 或不是 UTF-8 文本。"
        }
    }
}
