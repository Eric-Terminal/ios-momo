import AppCore
import Foundation
import Observation
import RuntimeCore

@MainActor
@Observable
final class ConfigurationController {
    var onRuntimeConfigurationCommitted: ((String) async throws -> Void)?
    var onSubscriptionScheduleChanged: (() -> Void)?

    private(set) var profiles: [ConfigurationProfile] = []
    private(set) var selectedProfileID: UUID?
    private(set) var activeGeneration: String?
    private(set) var scriptLogs: [ConfigurationScriptLog] = []
    private(set) var revisions: [UUID: [ConfigurationProfileRevision]] = [:]
    private(set) var isBusy = false
    private(set) var lastError: String?

    private var profileStore: ProfileLibraryStore?
    private var runtimeStore: RuntimeBundleStore?
    private var subscriptionSecretStore: SubscriptionSecretStore?
    private var sharedDefaults: UserDefaults?

    var selectedProfile: ConfigurationProfile? {
        profiles.first { $0.id == selectedProfileID }
    }

    var nextSubscriptionRefreshDate: Date? {
        profiles.compactMap(\.nextRefreshDate).min()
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
            try configureStoresIfNeeded()
            let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmedURL) else {
                throw SubscriptionHTTPError.invalidURL
            }
            let request = try SubscriptionHTTP.makeRequest(url: url)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard case let .updated(sourceYAML, validators) = try SubscriptionHTTP.interpret(
                data: data,
                response: response
            ) else {
                throw ConfigurationControllerError.unexpectedNotModified
            }
            guard let profileStore, let subscriptionSecretStore else {
                throw ConfigurationControllerError.storageUnavailable
            }
            let profile = ConfigurationProfile(
                name: name.isEmpty ? (url.host ?? "远程配置") : name,
                sourceKind: .remote,
                entityTag: validators.entityTag,
                lastModified: validators.lastModified,
                lastRefreshedAt: Date()
            )
            try validate(profile: profile, sourceYAML: sourceYAML)
            try subscriptionSecretStore.saveURL(trimmedURL, profileID: profile.id)
            do {
                try profileStore.saveProfile(profile, sourceYAML: sourceYAML)
            } catch {
                try? subscriptionSecretStore.deleteURL(profileID: profile.id)
                throw error
            }
            profiles.insert(profile, at: 0)
            selectedProfileID = profile.id
            sharedDefaults?.set(profile.id.uuidString, forKey: "selected-profile-id")
            try await compileSelected()
            onSubscriptionScheduleChanged?()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func updateEnhancements(
        profileID: UUID,
        mergeYAML: String,
        script: String,
        refreshIntervalMinutes: Int?
    ) async {
        isBusy = true
        defer { isBusy = false }
        do {
            guard let profileStore,
                  let index = profiles.firstIndex(where: { $0.id == profileID })
            else {
                throw ConfigurationControllerError.profileMissing
            }
            let source = try profileStore.loadSource(profileID: profileID)
            var updatedProfile = profiles[index]
            updatedProfile.mergeYAML = mergeYAML
            updatedProfile.script = script
            updatedProfile.refreshIntervalMinutes = refreshIntervalMinutes
            updatedProfile.updatedAt = Date()
            try profileStore.saveProfile(updatedProfile, sourceYAML: source)
            profiles[index] = updatedProfile
            revisions[profileID] = try profileStore.loadRevisions(profileID: profileID)
            if selectedProfileID == profileID {
                try await compileSelected()
            }
            onSubscriptionScheduleChanged?()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func refresh(_ profile: ConfigurationProfile) async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await refreshRemoteProfile(profileID: profile.id)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func loadRevisions(profileID: UUID) {
        do {
            revisions[profileID] = try profileStore?.loadRevisions(profileID: profileID) ?? []
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func restore(_ revision: ConfigurationProfileRevision) async {
        isBusy = true
        defer { isBusy = false }
        do {
            guard let profileStore,
                  let index = profiles.firstIndex(where: { $0.id == revision.profile.id })
            else {
                throw ConfigurationControllerError.profileMissing
            }
            let sourceYAML = try profileStore.loadRevisionSource(
                profileID: revision.profile.id,
                revisionID: revision.id
            )
            var restoredProfile = revision.profile
            restoredProfile.updatedAt = Date()
            try validate(profile: restoredProfile, sourceYAML: sourceYAML)
            try profileStore.saveProfile(restoredProfile, sourceYAML: sourceYAML)
            profiles[index] = restoredProfile
            revisions[restoredProfile.id] = try profileStore.loadRevisions(
                profileID: restoredProfile.id
            )
            if selectedProfileID == restoredProfile.id {
                try await compileSelected()
            }
            onSubscriptionScheduleChanged?()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func preview(profileID: UUID, mergeYAML: String, script: String) async -> String? {
        do {
            guard let profileStore,
                  let profile = profiles.first(where: { $0.id == profileID })
            else {
                throw ConfigurationControllerError.profileMissing
            }
            let sourceYAML = try profileStore.loadSource(profileID: profileID)
            let compiled = try await Task.detached {
                try ConfigurationCompiler().compile(
                    sourceYAML: sourceYAML,
                    profileName: profile.name,
                    enhancements: [
                        ConfigurationEnhancement(
                            name: profile.name,
                            mergeYAML: mergeYAML,
                            script: script
                        ),
                    ]
                )
            }.value
            let object = try JSONSerialization.jsonObject(with: compiled.canonicalJSON)
            let prettyJSON = try JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            lastError = nil
            return String(decoding: prettyJSON, as: UTF8.self)
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func refreshDueSubscriptions() async {
        guard !isBusy else { return }
        let dueProfileIDs = profiles.filter { $0.needsRefresh() }.map(\.id)
        guard !dueProfileIDs.isEmpty else { return }
        isBusy = true
        defer { isBusy = false }
        for profileID in dueProfileIDs {
            do {
                try await refreshRemoteProfile(profileID: profileID)
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func delete(_ profile: ConfigurationProfile) async {
        guard profiles.count > 1 else {
            lastError = ConfigurationControllerError.cannotDeleteLastProfile.localizedDescription
            return
        }
        do {
            try profileStore?.deleteProfile(profileID: profile.id)
            if profile.sourceKind == .remote {
                try subscriptionSecretStore?.deleteURL(profileID: profile.id)
            }
            profiles.removeAll { $0.id == profile.id }
            revisions.removeValue(forKey: profile.id)
            if selectedProfileID == profile.id, let replacement = profiles.first {
                await select(replacement)
            }
            onSubscriptionScheduleChanged?()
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
        try validate(profile: profile, sourceYAML: sourceYAML)
        try profileStore.saveProfile(profile, sourceYAML: sourceYAML)
        profiles.insert(profile, at: 0)
        selectedProfileID = profile.id
        sharedDefaults?.set(profile.id.uuidString, forKey: "selected-profile-id")
        try await compileSelected()
        lastError = nil
    }

    private func refreshRemoteProfile(profileID: UUID) async throws {
        guard let profileStore,
              let subscriptionSecretStore,
              let index = profiles.firstIndex(where: { $0.id == profileID }),
              profiles[index].sourceKind == .remote
        else {
            throw ConfigurationControllerError.profileMissing
        }
        var profile = profiles[index]
        let urlString = try subscriptionSecretStore.loadURL(profileID: profileID)
        guard let url = URL(string: urlString) else {
            throw SubscriptionHTTPError.invalidURL
        }
        let request = try SubscriptionHTTP.makeRequest(
            url: url,
            validators: SubscriptionValidators(
                entityTag: profile.entityTag,
                lastModified: profile.lastModified
            )
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        let sourceYAML: String
        switch try SubscriptionHTTP.interpret(data: data, response: response) {
        case .notModified:
            sourceYAML = try profileStore.loadSource(profileID: profileID)
        case let .updated(updatedSource, validators):
            try validate(profile: profile, sourceYAML: updatedSource)
            sourceYAML = updatedSource
            profile.entityTag = validators.entityTag
            profile.lastModified = validators.lastModified
            profile.updatedAt = Date()
        }
        profile.lastRefreshedAt = Date()
        try profileStore.saveProfile(profile, sourceYAML: sourceYAML)
        profiles[index] = profile
        profiles.sort { $0.updatedAt > $1.updatedAt }
        if selectedProfileID == profileID {
            try await compileSelected()
        }
        onSubscriptionScheduleChanged?()
    }

    private func validate(profile: ConfigurationProfile, sourceYAML: String) throws {
        let compiled = try ConfigurationCompiler().compile(
            sourceYAML: sourceYAML,
            profileName: profile.name,
            enhancements: [
                ConfigurationEnhancement(
                    name: profile.name,
                    mergeYAML: profile.mergeYAML,
                    script: profile.script
                ),
            ]
        )
        _ = try TunnelNetworkConfigurationCompiler.compile(
            canonicalJSON: compiled.canonicalJSON
        )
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
        let prepared = try await RuntimeConfigurationPreparer.prepare(
            canonicalJSON: compiled.canonicalJSON
        )
        let networkConfiguration = try TunnelNetworkConfigurationCompiler.compile(
            canonicalJSON: prepared.canonicalJSON
        )
        let networkConfigurationData = try JSONEncoder().encode(networkConfiguration)
        let previousGeneration = try? runtimeStore.loadCurrent().manifest.generation
        let generation = UUID().uuidString.lowercased()
        _ = try await Task.detached {
            try runtimeStore.commit(
                generation: generation,
                payloads: [
                    RuntimeBundlePayload(
                        relativePath: "canonical.json",
                        data: prepared.canonicalJSON
                    ),
                    RuntimeBundlePayload(
                        relativePath: "network-settings.json",
                        data: networkConfigurationData
                    ),
                ] + prepared.resources
            )
        }.value
        do {
            try await onRuntimeConfigurationCommitted?(generation)
            activeGeneration = generation
            scriptLogs = compiled.scriptLogs
            try await Task.detached {
                try runtimeStore.prune(keepingNewest: 3)
            }.value
        } catch {
            if let previousGeneration {
                try runtimeStore.activate(generation: previousGeneration)
                activeGeneration = previousGeneration
            }
            throw error
        }
    }

    private func configureStoresIfNeeded() throws {
        if profileStore != nil, runtimeStore != nil, subscriptionSecretStore != nil {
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
        subscriptionSecretStore = SubscriptionSecretStore(
            service: "\(Bundle.main.bundleIdentifier ?? "io.clashverge.ios").subscription-url"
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
    case missingInfoValue(String)
    case profileMissing
    case storageUnavailable
    case unexpectedNotModified

    var errorDescription: String? {
        switch self {
        case let .appGroupUnavailable(identifier): "无法访问 App Group 容器：\(identifier)"
        case .cannotDeleteLastProfile: "至少需要保留一个配置。"
        case let .missingInfoValue(key): "应用缺少有效配置：\(key)"
        case .profileMissing: "没有找到要编译的配置。"
        case .storageUnavailable: "配置存储尚未准备完成。"
        case .unexpectedNotModified: "首次下载订阅时服务器意外返回未修改。"
        }
    }
}
