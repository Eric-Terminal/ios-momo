import AppCore
import Foundation
import NetworkExtension
import Observation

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
}

private enum ProductConfigurationError: LocalizedError {
    case missingInfoValue(String)

    var errorDescription: String? {
        switch self {
        case let .missingInfoValue(key):
            "Info.plist 缺少有效配置：\(key)"
        }
    }
}
