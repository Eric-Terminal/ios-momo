import Foundation
import MihomoKit
import NetworkExtension
import Observation
import RuntimeCore
import TrafficInspectionCore
import TunnelCore

@MainActor
@Observable
final class TunnelController {
    enum Status: Equatable {
        case loading
        case unavailable
        case disconnected
        case connecting
        case connected
        case reasserting
        case disconnecting
        case invalid

        var title: String {
            switch self {
            case .loading: "正在读取"
            case .unavailable: "尚未配置"
            case .disconnected: "未连接"
            case .connecting: "正在连接"
            case .connected: "已连接"
            case .reasserting: "正在恢复"
            case .disconnecting: "正在断开"
            case .invalid: "配置异常"
            }
        }
    }

    private(set) var status = Status.loading
    private(set) var lastError: String?
    private(set) var metrics: MihomoMetrics?
    var runningStack: String? {
        status == .connected ? metrics?.stack : nil
    }

    private(set) var proxyGroups: [MihomoProxyGroup] = []
    private(set) var connections = MihomoConnectionsSnapshot(
        uploadTotal: 0,
        downloadTotal: 0,
        total: 0,
        truncated: false,
        connections: []
    )
    private(set) var rules = MihomoRulesPage(total: 0, offset: 0, rules: [])
    private(set) var ruleProviders = MihomoRuleProvidersSnapshot(providers: [])
    private(set) var logs = MihomoLogsPage(total: 0, offset: 0, logs: [])
    private(set) var inspectionSessions = TrafficInspectionSessionsPage(
        total: 0,
        offset: 0,
        sessions: []
    )
    private(set) var inspectionStatus = TrafficInspectionStatus(
        enabled: false,
        pressureLevel: 0,
        activeSessions: 0,
        capturedSessions: 0,
        bodyCaptureEnabled: false
    )
    private(set) var testingProxyKeys: Set<String> = []
    private(set) var testingProxyGroupNames: Set<String> = []
    private(set) var isOnDemandEnabled = false
    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?
    private var connectionWatchdog: Task<Void, Never>?
    private var expectsDisconnect = false

    func reload() async {
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            manager = managers.first(where: isManagedTunnel)
            isOnDemandEnabled = manager?.isOnDemandEnabled == true
            observeStatusChanges()
            updateStatus()
            lastError = nil
        } catch {
            status = .invalid
            lastError = error.localizedDescription
        }
    }

    func installConfiguration(stack: ProxyStack = .system) async {
        do {
            let manager = self.manager ?? NETunnelProviderManager()
            let tunnelProtocol = NETunnelProviderProtocol()
            tunnelProtocol.providerBundleIdentifier = try requiredInfoValue(
                forKey: "PacketTunnelProviderBundleIdentifier"
            )
            tunnelProtocol.serverAddress = "Clash Verge iOS"
            tunnelProtocol.providerConfiguration = [
                "appGroupIdentifier": try requiredInfoValue(forKey: "AppGroupIdentifier"),
                "stack": stack.rawValue,
            ]

            manager.localizedDescription = "Clash Verge iOS"
            manager.protocolConfiguration = tunnelProtocol
            manager.isEnabled = true
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()

            self.manager = manager
            isOnDemandEnabled = manager.isOnDemandEnabled
            observeStatusChanges()
            updateStatus()
            lastError = nil
        } catch {
            status = .invalid
            lastError = error.localizedDescription
        }
    }

    func disconnect() {
        expectsDisconnect = true
        connectionWatchdog?.cancel()
        connectionWatchdog = nil
        manager?.connection.stopVPNTunnel()
    }

    func connect(generation: String, stack: ProxyStack) {
        guard let manager else {
            status = .unavailable
            lastError = "请先安装 VPN 配置。"
            return
        }
        do {
            expectsDisconnect = false
            try manager.connection.startVPNTunnel(options: [
                "generation": generation as NSString,
                "stack": stack.rawValue as NSString,
            ])
            status = .connecting
            beginConnectionWatchdog()
            lastError = nil
        } catch {
            status = .invalid
            lastError = error.localizedDescription
        }
    }

    func restart(generation: String, stack: ProxyStack) async {
        guard let manager else {
            status = .unavailable
            lastError = "请先安装 VPN 配置。"
            return
        }
        expectsDisconnect = true
        connectionWatchdog?.cancel()
        connectionWatchdog = nil
        manager.connection.stopVPNTunnel()
        for _ in 0 ..< 40 {
            if manager.connection.status == .disconnected {
                updateStatus()
                connect(generation: generation, stack: stack)
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        lastError = "等待系统断开 VPN 超时，未执行重新连接。"
    }

    func setOnDemandEnabled(_ enabled: Bool, stack: ProxyStack) async {
        do {
            guard let manager else {
                throw ProductConfigurationError.providerSessionUnavailable
            }
            try updateProviderStack(stack, manager: manager)
            manager.onDemandRules = enabled ? [NEOnDemandRuleConnect()] : []
            manager.isOnDemandEnabled = enabled
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            isOnDemandEnabled = manager.isOnDemandEnabled
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func updateDefaultStack(_ stack: ProxyStack) async {
        do {
            guard let manager else { return }
            try updateProviderStack(stack, manager: manager)
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func refreshMetrics() async {
        await performControlRequest {
            let snapshot = try await decodeResponse(
                TunnelMessageRequest(command: .metrics),
                as: MihomoMetrics.self
            )
            if status == .connected, !Task.isCancelled {
                metrics = snapshot
            }
        }
    }

    func refreshProxyGroups() async {
        await performControlRequest {
            proxyGroups = try await decodeResponse(
                TunnelMessageRequest(command: .proxies),
                as: MihomoProxyGroupsSnapshot.self
            ).groups
        }
    }

    func refreshConnections() async {
        await performControlRequest {
            connections = try await decodeResponse(
                TunnelMessageRequest(command: .connections, limit: 200),
                as: MihomoConnectionsSnapshot.self
            )
        }
    }

    func refreshRules(offset: Int32 = 0) async {
        await performControlRequest {
            rules = try await decodeResponse(
                TunnelMessageRequest(command: .rules, offset: offset, limit: 200),
                as: MihomoRulesPage.self
            )
        }
    }

    func refreshRuleProviders() async {
        await performControlRequest {
            ruleProviders = try await decodeResponse(
                TunnelMessageRequest(command: .ruleProviders),
                as: MihomoRuleProvidersSnapshot.self
            )
        }
    }

    func refreshLogs(offset: Int32 = 0) async {
        await performControlRequest {
            logs = try await decodeResponse(
                TunnelMessageRequest(command: .logs, offset: offset, limit: 200),
                as: MihomoLogsPage.self
            )
        }
    }

    func refreshInspection(offset: Int32 = 0) async {
        await performControlRequest {
            inspectionSessions = try await decodeResponse(
                TunnelMessageRequest(
                    command: .inspectionSessions,
                    offset: offset,
                    limit: 100
                ),
                as: TrafficInspectionSessionsPage.self
            )
            inspectionStatus = try await decodeResponse(
                TunnelMessageRequest(command: .inspectionStatus),
                as: TrafficInspectionStatus.self
            )
        }
    }

    func clearInspectionSessions() async {
        await performControlRequest {
            _ = try await send(TunnelMessageRequest(command: .clearInspectionSessions))
            inspectionSessions = TrafficInspectionSessionsPage(total: 0, offset: 0, sessions: [])
        }
    }

    func selectProxy(groupName: String, proxyName: String) async {
        await performControlRequest {
            _ = try await send(
                TunnelMessageRequest(
                    command: .selectProxy,
                    groupName: groupName,
                    proxyName: proxyName
                )
            )
            proxyGroups = try await decodeResponse(
                TunnelMessageRequest(command: .proxies),
                as: MihomoProxyGroupsSnapshot.self
            ).groups
        }
    }

    func testProxy(
        groupName: String,
        proxyName: String,
        testURL: String,
        timeoutMilliseconds: Int32
    ) async {
        let key = proxyTestKey(groupName: groupName, proxyName: proxyName)
        guard testingProxyKeys.insert(key).inserted else { return }
        defer { testingProxyKeys.remove(key) }
        await performControlRequest {
            _ = try await decodeResponse(
                TunnelMessageRequest(
                    command: .testProxy,
                    groupName: groupName,
                    proxyName: proxyName,
                    testURL: testURL,
                    timeoutMilliseconds: timeoutMilliseconds
                ),
                as: MihomoDelayTestResult.self
            )
            proxyGroups = try await decodeResponse(
                TunnelMessageRequest(command: .proxies),
                as: MihomoProxyGroupsSnapshot.self
            ).groups
        }
    }

    func testProxyGroup(
        groupName: String,
        testURL: String,
        timeoutMilliseconds: Int32
    ) async {
        guard testingProxyGroupNames.insert(groupName).inserted else { return }
        defer { testingProxyGroupNames.remove(groupName) }
        await performControlRequest {
            let response = try await send(
                TunnelMessageRequest(
                    command: .testProxyGroup,
                    groupName: groupName,
                    testURL: testURL,
                    timeoutMilliseconds: timeoutMilliseconds
                )
            )
            if let remoteError = try? JSONDecoder().decode(
                TunnelMessageErrorResponse.self,
                from: response
            ) {
                throw ProductConfigurationError.providerMessage(remoteError.error)
            }
            proxyGroups = try await decodeResponse(
                TunnelMessageRequest(command: .proxies),
                as: MihomoProxyGroupsSnapshot.self
            ).groups
        }
    }

    func isTestingProxy(groupName: String, proxyName: String) -> Bool {
        testingProxyGroupNames.contains(groupName)
            || testingProxyKeys.contains(proxyTestKey(groupName: groupName, proxyName: proxyName))
    }

    func closeConnection(id: String) async {
        await performControlRequest {
            _ = try await send(
                TunnelMessageRequest(command: .closeConnection, connectionID: id)
            )
            connections = try await decodeResponse(
                TunnelMessageRequest(command: .connections, limit: 200),
                as: MihomoConnectionsSnapshot.self
            )
        }
    }

    func closeAllConnections() async {
        await performControlRequest {
            _ = try await send(TunnelMessageRequest(command: .closeAllConnections))
            connections = try await decodeResponse(
                TunnelMessageRequest(command: .connections, limit: 200),
                as: MihomoConnectionsSnapshot.self
            )
        }
    }

    func setMode(_ mode: MihomoTunnelMode) async {
        await performControlRequest {
            _ = try await send(
                TunnelMessageRequest(command: .setMode, mode: mode.rawValue)
            )
            metrics = try await decodeResponse(
                TunnelMessageRequest(command: .metrics),
                as: MihomoMetrics.self
            )
        }
    }

    func reloadConfiguration(generation: String) async throws {
        guard status == .connected || status == .reasserting else { return }
        let response = try await send(
            TunnelMessageRequest(command: .reload, generation: generation)
        )
        if let remoteError = try? JSONDecoder().decode(
            TunnelMessageErrorResponse.self,
            from: response
        ) {
            throw ProductConfigurationError.providerMessage(remoteError.error)
        }
    }

    private func isManagedTunnel(_ candidate: NETunnelProviderManager) -> Bool {
        guard
            let expectedIdentifier = Bundle.main.object(
                forInfoDictionaryKey: "PacketTunnelProviderBundleIdentifier"
            ) as? String,
            let tunnelProtocol = candidate.protocolConfiguration as? NETunnelProviderProtocol
        else {
            return false
        }
        return tunnelProtocol.providerBundleIdentifier == expectedIdentifier
    }

    private func proxyTestKey(groupName: String, proxyName: String) -> String {
        "\(groupName)\u{0}\(proxyName)"
    }

    private func observeStatusChanges() {
        if let statusObserver {
            NotificationCenter.default.removeObserver(statusObserver)
        }
        guard let connection = manager?.connection else {
            statusObserver = nil
            return
        }
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: connection,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateStatus()
            }
        }
    }

    private func updateStatus() {
        guard let manager else {
            status = .unavailable
            metrics = nil
            return
        }
        let previousStatus = status
        let connectionStatus = manager.connection.status
        switch connectionStatus {
        case .invalid: status = .invalid
        case .disconnected: status = .disconnected
        case .connecting: status = .connecting
        case .connected: status = .connected
        case .reasserting: status = .reasserting
        case .disconnecting: status = .disconnecting
        @unknown default: status = .invalid
        }
        if status != .connected {
            metrics = nil
        }
        if connectionStatus != .connecting {
            connectionWatchdog?.cancel()
            connectionWatchdog = nil
        }
        if connectionStatus == .disconnected {
            let shouldFetchError = !expectsDisconnect
                && [.connecting, .connected, .reasserting].contains(previousStatus)
            expectsDisconnect = false
            if shouldFetchError {
                fetchLastDisconnectError(from: manager.connection)
            }
        }
    }

    private func updateProviderStack(
        _ stack: ProxyStack,
        manager: NETunnelProviderManager
    ) throws {
        guard let tunnelProtocol = manager.protocolConfiguration as? NETunnelProviderProtocol else {
            throw ProductConfigurationError.providerConfigurationUnavailable
        }
        var configuration = tunnelProtocol.providerConfiguration ?? [:]
        configuration["stack"] = stack.rawValue
        tunnelProtocol.providerConfiguration = configuration
        manager.protocolConfiguration = tunnelProtocol
    }

    private func beginConnectionWatchdog() {
        connectionWatchdog?.cancel()
        connectionWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self, status == .connecting else { return }
            expectsDisconnect = true
            manager?.connection.stopVPNTunnel()
            lastError = "VPN 在 30 秒内没有完成启动，已停止本次连接。"
        }
    }

    private func fetchLastDisconnectError(from connection: NEVPNConnection) {
        connection.fetchLastDisconnectError { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                self?.lastError = error.localizedDescription
            }
        }
    }

    private func requiredInfoValue(forKey key: String) throws -> String {
        guard
            let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
            !value.isEmpty,
            !value.hasPrefix("$(")
        else {
            throw ProductConfigurationError.missingInfoValue(key)
        }
        return value
    }

    private func performControlRequest(_ operation: () async throws -> Void) async {
        guard status == .connected else {
            return
        }
        do {
            try await operation()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func decodeResponse<Value: Decodable>(
        _ request: TunnelMessageRequest,
        as type: Value.Type
    ) async throws -> Value {
        let data = try await send(request)
        if let remoteError = try? JSONDecoder().decode(TunnelMessageErrorResponse.self, from: data) {
            throw ProductConfigurationError.providerMessage(remoteError.error)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    private func send(_ request: TunnelMessageRequest) async throws -> Data {
        guard let session = manager?.connection as? NETunnelProviderSession else {
            throw ProductConfigurationError.providerSessionUnavailable
        }
        let message = try JSONEncoder().encode(request)
        return try await withCheckedThrowingContinuation { continuation in
            let continuation = ProviderMessageContinuation(continuation)
            continuation.scheduleTimeout()
            do {
                try session.sendProviderMessage(message) { response in
                    if let response {
                        continuation.resume(returning: response)
                    } else {
                        continuation.resume(
                            throwing: ProductConfigurationError.emptyProviderResponse
                        )
                    }
                }
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

private enum ProductConfigurationError: LocalizedError {
    case missingInfoValue(String)
    case emptyProviderResponse
    case providerMessage(String)
    case providerMessageTimedOut
    case providerSessionUnavailable
    case providerConfigurationUnavailable

    var errorDescription: String? {
        switch self {
        case let .missingInfoValue(key):
            "Info.plist 缺少有效配置：\(key)"
        case .emptyProviderResponse:
            "Packet Tunnel 没有返回控制消息。"
        case let .providerMessage(message):
            message
        case .providerMessageTimedOut:
            "Packet Tunnel 控制消息在 10 秒内没有返回。"
        case .providerSessionUnavailable:
            "当前 VPN 连接不是 Packet Tunnel 会话。"
        case .providerConfigurationUnavailable:
            "当前 VPN 配置不是 Packet Tunnel 配置。"
        }
    }
}

private final class ProviderMessageContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var timeoutTask: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<Data, Error>) {
        self.continuation = continuation
    }

    func scheduleTimeout() {
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.resume(throwing: ProductConfigurationError.providerMessageTimedOut)
        }
    }

    func resume(returning data: Data) {
        let resources = takeResources()
        resources.1?.cancel()
        resources.0?.resume(returning: data)
    }

    func resume(throwing error: Error) {
        let resources = takeResources()
        resources.1?.cancel()
        resources.0?.resume(throwing: error)
    }

    private func takeResources() -> (CheckedContinuation<Data, Error>?, Task<Void, Never>?) {
        lock.withLock {
            let resources = (continuation, timeoutTask)
            continuation = nil
            timeoutTask = nil
            return resources
        }
    }
}
