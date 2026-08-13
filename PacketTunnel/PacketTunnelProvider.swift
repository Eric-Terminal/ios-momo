import AppCore
import Darwin
import MihomoKit
import NetworkExtension
import TunnelCore

final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    private let lifecycle = MihomoCoreLifecycle(backend: NativeMihomoBackend())
    private var memoryMonitor: PacketTunnelMemoryMonitor?

    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let completion = StartCompletion(completionHandler)
        let requestedOptions = RequestedStartOptions(options)
        Task { [self, completion, requestedOptions] in
            do {
                let loadedBundle = try loadCurrentRuntimeBundle()
                let request = try makeStartRequest(
                    options: requestedOptions,
                    loadedBundle: loadedBundle
                )
                try await setTunnelNetworkSettings(makeNetworkSettings())
                let tunnelFileDescriptor = try locateTunnelFileDescriptor()
                let configURL = loadedBundle.directoryURL.appendingPathComponent("canonical.json")
                try await lifecycle.start(
                    configuration: MihomoCoreStartConfiguration(
                        configDirectory: loadedBundle.directoryURL.path,
                        configPath: configURL.path,
                        stack: request.stack,
                        tunnelFileDescriptor: tunnelFileDescriptor
                    )
                )
                let appGroupContainer = loadedBundle.directoryURL
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                let memoryMonitor = PacketTunnelMemoryMonitor(
                    lifecycle: lifecycle,
                    diagnosticURL: appGroupContainer
                        .appendingPathComponent("Diagnostics", isDirectory: true)
                        .appendingPathComponent("last-memory-termination.json"),
                    generation: request.generation,
                    stack: request.stack
                ) { [weak self] error in
                    self?.cancelTunnelWithError(error)
                }
                memoryMonitor.start()
                self.memoryMonitor = memoryMonitor
                completion.call(nil)
            } catch {
                memoryMonitor?.stop()
                memoryMonitor = nil
                try? await lifecycle.stop()
                completion.call(error)
            }
        }
    }

    override func stopTunnel(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        let completion = StopCompletion(completionHandler)
        Task { [self, completion] in
            memoryMonitor?.stop()
            memoryMonitor = nil
            try? await lifecycle.stop()
            completion.call()
        }
    }

    private func loadCurrentRuntimeBundle() throws -> LoadedRuntimeBundle {
        let appGroupIdentifier = try requiredInfoValue(forKey: "AppGroupIdentifier")
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) else {
            throw PacketTunnelError.appGroupUnavailable(appGroupIdentifier)
        }
        let store = RuntimeBundleStore(
            rootURL: containerURL.appendingPathComponent("Runtime", isDirectory: true)
        )
        let loadedBundle = try store.loadCurrent()
        guard loadedBundle.manifest.files.contains(where: { $0.relativePath == "canonical.json" }) else {
            throw PacketTunnelError.canonicalConfigurationMissing
        }
        return loadedBundle
    }

    private func makeStartRequest(
        options: RequestedStartOptions,
        loadedBundle: LoadedRuntimeBundle
    ) throws -> TunnelStartRequest {
        let requestedGeneration = options.generation
        if let requestedGeneration,
           requestedGeneration != loadedBundle.manifest.generation
        {
            throw PacketTunnelError.generationMismatch(
                expected: requestedGeneration,
                actual: loadedBundle.manifest.generation
            )
        }
        let stackName = options.stack ?? ProxyStack.system.rawValue
        guard let stack = ProxyStack(rawValue: stackName) else {
            throw PacketTunnelError.invalidStack(stackName)
        }
        return TunnelStartRequest(
            generation: loadedBundle.manifest.generation,
            stack: stack
        )
    }

    private func makeNetworkSettings() -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "198.18.0.1")

        let ipv4 = NEIPv4Settings(
            addresses: ["198.18.0.1"],
            subnetMasks: ["255.255.0.0"]
        )
        ipv4.includedRoutes = [NEIPv4Route.default()]
        settings.ipv4Settings = ipv4

        let ipv6 = NEIPv6Settings(
            addresses: ["fd00:198:18::1"],
            networkPrefixLengths: [64]
        )
        ipv6.includedRoutes = [NEIPv6Route.default()]
        settings.ipv6Settings = ipv6

        let dns = NEDNSSettings(servers: ["198.18.0.2"])
        dns.matchDomains = [""]
        settings.dnsSettings = dns
        settings.mtu = 9_000
        return settings
    }

    private func locateTunnelFileDescriptor() throws -> Int32 {
        let preferred = (packetFlow.value(forKeyPath: "socket.fileDescriptor") as? NSNumber)?.int32Value
        let maximum = min(Int32(getdtablesize()), 4_096)
        return try TunnelFileDescriptorLocator().locate(
            preferredFileDescriptor: preferred,
            candidates: 0 ..< maximum
        )
    }

    private func requiredInfoValue(forKey key: String) throws -> String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty,
              !value.hasPrefix("$(")
        else {
            throw PacketTunnelError.missingInfoValue(key)
        }
        return value
    }
}

private struct RequestedStartOptions: Sendable {
    let generation: String?
    let stack: String?

    init(_ options: [String: NSObject]?) {
        generation = (options?["generation"] as? NSString).map(String.init)
        stack = (options?["stack"] as? NSString).map(String.init)
    }
}

private final class StartCompletion: @unchecked Sendable {
    private let closure: (Error?) -> Void

    init(_ closure: @escaping (Error?) -> Void) {
        self.closure = closure
    }

    func call(_ error: Error?) {
        closure(error)
    }
}

private final class StopCompletion: @unchecked Sendable {
    private let closure: () -> Void

    init(_ closure: @escaping () -> Void) {
        self.closure = closure
    }

    func call() {
        closure()
    }
}

private enum PacketTunnelError: LocalizedError {
    case appGroupUnavailable(String)
    case canonicalConfigurationMissing
    case generationMismatch(expected: String, actual: String)
    case invalidStack(String)
    case missingInfoValue(String)

    var errorDescription: String? {
        switch self {
        case let .appGroupUnavailable(identifier):
            "无法访问 App Group 容器：\(identifier)"
        case .canonicalConfigurationMissing:
            "当前运行配置缺少 canonical.json。"
        case let .generationMismatch(expected, actual):
            "启动配置代次不一致，期望 \(expected)，实际 \(actual)。"
        case let .invalidStack(stack):
            "不支持的 TUN 栈：\(stack)"
        case let .missingInfoValue(key):
            "Packet Tunnel 缺少有效配置：\(key)"
        }
    }
}
