import Foundation
import MihomoKit
import NetworkExtension
import Observation
import RuntimeCore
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
        case disconnecting
        case invalid

        var title: String {
            switch self {
            case .loading: "正在读取"
            case .unavailable: "尚未配置"
            case .disconnected: "未连接"
            case .connecting: "正在连接"
            case .connected: "已连接"
            case .disconnecting: "正在断开"
            case .invalid: "配置异常"
            }
        }
    }

    private(set) var status = Status.loading
    private(set) var lastError: String?
    private(set) var metrics: MihomoMetrics?
    private(set) var proxyGroups: [MihomoProxyGroup] = []
    private(set) var connections = MihomoConnectionsSnapshot(
        uploadTotal: 0,
        downloadTotal: 0,
        total: 0,
        truncated: false,
        connections: []
    )
    private(set) var rules = MihomoRulesPage(total: 0, offset: 0, rules: [])
    private(set) var logs = MihomoLogsPage(total: 0, offset: 0, logs: [])
    private(set) var testingProxyKeys: Set<String> = []
    private(set) var testingProxyGroupNames: Set<String> = []
    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?

    func reload() async {
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            manager = managers.first(where: isManagedTunnel)
            observeStatusChanges()
            updateStatus()
            lastError = nil
        } catch {
            status = .invalid
            lastError = error.localizedDescription
        }
    }

    func installConfiguration() async {
        do {
            let manager = self.manager ?? NETunnelProviderManager()
            let tunnelProtocol = NETunnelProviderProtocol()
            tunnelProtocol.providerBundleIdentifier = try requiredInfoValue(
                forKey: "PacketTunnelProviderBundleIdentifier"
            )
            tunnelProtocol.serverAddress = "Clash Verge iOS"
            tunnelProtocol.providerConfiguration = [
                "appGroupIdentifier": try requiredInfoValue(forKey: "AppGroupIdentifier"),
            ]

            manager.localizedDescription = "Clash Verge iOS"
            manager.protocolConfiguration = tunnelProtocol
            manager.isEnabled = true
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()

            self.manager = manager
            observeStatusChanges()
            updateStatus()
            lastError = nil
        } catch {
            status = .invalid
            lastError = error.localizedDescription
        }
    }

    func disconnect() {
        manager?.connection.stopVPNTunnel()
    }

    func connect(generation: String, stack: ProxyStack) {
        guard let manager else {
            status = .unavailable
            lastError = "请先安装 VPN 配置。"
            return
        }
        do {
            try manager.connection.startVPNTunnel(options: [
                "generation": generation as NSString,
                "stack": stack.rawValue as NSString,
            ])
            updateStatus()
            lastError = nil
        } catch {
            status = .invalid
            lastError = error.localizedDescription
        }
    }

    func refreshMetrics() async {
        await performControlRequest {
            metrics = try await decodeResponse(
                TunnelMessageRequest(command: .metrics),
                as: MihomoMetrics.self
            )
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

    func refreshLogs(offset: Int32 = 0) async {
        await performControlRequest {
            logs = try await decodeResponse(
                TunnelMessageRequest(command: .logs, offset: offset, limit: 200),
                as: MihomoLogsPage.self
            )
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

    func reloadConfiguration(generation: String) async throws {
        guard status == .connected else { return }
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
            return
        }
        switch manager.connection.status {
        case .invalid: status = .invalid
        case .disconnected: status = .disconnected
        case .connecting, .reasserting: status = .connecting
        case .connected: status = .connected
        case .disconnecting: status = .disconnecting
        @unknown default: status = .invalid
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
        return try JSONDecoder().decode(type, from: data)
    }

    private func send(_ request: TunnelMessageRequest) async throws -> Data {
        guard let session = manager?.connection as? NETunnelProviderSession else {
            throw ProductConfigurationError.providerSessionUnavailable
        }
        let message = try JSONEncoder().encode(request)
        return try await withCheckedThrowingContinuation { continuation in
            let continuation = ProviderMessageContinuation(continuation)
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
    case providerSessionUnavailable

    var errorDescription: String? {
        switch self {
        case let .missingInfoValue(key):
            "Info.plist 缺少有效配置：\(key)"
        case .emptyProviderResponse:
            "Packet Tunnel 没有返回控制消息。"
        case let .providerMessage(message):
            message
        case .providerSessionUnavailable:
            "当前 VPN 连接不是 Packet Tunnel 会话。"
        }
    }
}

private final class ProviderMessageContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?

    init(_ continuation: CheckedContinuation<Data, Error>) {
        self.continuation = continuation
    }

    func resume(returning data: Data) {
        lock.withLock {
            continuation?.resume(returning: data)
            continuation = nil
        }
    }

    func resume(throwing error: Error) {
        lock.withLock {
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }
}
