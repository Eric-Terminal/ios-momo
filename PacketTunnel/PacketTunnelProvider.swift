import Darwin
import MihomoKit
import NetworkExtension
import RuntimeCore
import TunnelCore

final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    private let lifecycle = MihomoCoreLifecycle(backend: NativeMihomoBackend())
    private var memoryMonitor: PacketTunnelMemoryMonitor?
    private var packetFlowBridge: PacketFlowBridge?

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
                let dataPath = try makeDataPath()
                let configURL = loadedBundle.directoryURL.appendingPathComponent("canonical.json")
                try await lifecycle.start(
                    configuration: MihomoCoreStartConfiguration(
                        configDirectory: loadedBundle.directoryURL.path,
                        configPath: configURL.path,
                        stack: request.stack,
                        tunnelFileDescriptor: dataPath.fileDescriptor,
                        dataPath: dataPath.bridge == nil ? .directUTUN : .packetFlow
                    )
                )
                if let bridge = dataPath.bridge {
                    try bridge.start(packetFlow: packetFlow)
                    bridge.releaseCoreFileDescriptor()
                    packetFlowBridge = bridge
                }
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
                packetFlowBridge?.stop()
                packetFlowBridge = nil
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
            packetFlowBridge?.stop()
            packetFlowBridge = nil
            memoryMonitor?.stop()
            memoryMonitor = nil
            try? await lifecycle.stop()
            completion.call()
        }
    }

    override func handleAppMessage(
        _ messageData: Data,
        completionHandler: ((Data?) -> Void)? = nil
    ) {
        let completion = MessageCompletion(completionHandler)
        guard messageData.count <= 64 * 1_024 else {
            completion.call(errorResponse("控制消息超过 64 KiB 限制。"))
            return
        }
        let request: TunnelMessageRequest
        do {
            request = try JSONDecoder().decode(TunnelMessageRequest.self, from: messageData)
            guard request.version == TunnelMessageRequest.currentVersion else {
                throw PacketTunnelError.unsupportedMessageVersion(request.version)
            }
        } catch {
            completion.call(errorResponse(error.localizedDescription))
            return
        }

        Task { [self, completion, request] in
            do {
                let response: Data
                switch request.command {
                case .metrics:
                    let coreMetrics = try await lifecycle.copyJSON(section: .metrics)
                    if var object = try JSONSerialization.jsonObject(with: coreMetrics) as? [String: Any] {
                        if let footprint = try? ProcessMemoryFootprint.current() {
                            object["physicalFootprintBytes"] = footprint
                        }
                        if let snapshot = packetFlowBridge?.snapshot() {
                            object["dataPath"] = "packet-flow"
                            object["bridgePacketsToCore"] = snapshot.packetsToCore
                            object["bridgePacketsToFlow"] = snapshot.packetsToFlow
                            object["bridgeDroppedToCore"] = snapshot.droppedToCore
                            object["bridgeDroppedToFlow"] = snapshot.droppedToFlow
                        } else {
                            object["dataPath"] = "direct-utun"
                        }
                        response = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
                    } else {
                        response = coreMetrics
                    }
                case .proxies:
                    response = try await lifecycle.copyJSON(section: .proxies)
                case .connections:
                    response = try await lifecycle.copyJSON(
                        section: .connections,
                        limit: request.limit ?? 200
                    )
                case .rules:
                    response = try await lifecycle.copyJSON(
                        section: .rules,
                        offset: request.offset ?? 0,
                        limit: request.limit ?? 200
                    )
                case .logs:
                    response = try await lifecycle.copyJSON(
                        section: .logs,
                        offset: request.offset ?? 0,
                        limit: request.limit ?? 200
                    )
                case .selectProxy:
                    guard let groupName = request.groupName,
                          let proxyName = request.proxyName
                    else {
                        throw PacketTunnelError.messageArgumentMissing("groupName/proxyName")
                    }
                    try await lifecycle.selectProxy(groupName: groupName, proxyName: proxyName)
                    response = Data("{\"ok\":true}".utf8)
                case .testProxy:
                    guard let groupName = request.groupName,
                          let proxyName = request.proxyName,
                          let testURL = request.testURL,
                          let timeoutMilliseconds = request.timeoutMilliseconds
                    else {
                        throw PacketTunnelError.messageArgumentMissing(
                            "groupName/proxyName/testURL/timeoutMilliseconds"
                        )
                    }
                    let delay = try await lifecycle.testProxy(
                        groupName: groupName,
                        proxyName: proxyName,
                        testURL: testURL,
                        timeoutMilliseconds: timeoutMilliseconds
                    )
                    response = try JSONEncoder().encode(MihomoDelayTestResult(delay: delay))
                case .testProxyGroup:
                    guard let groupName = request.groupName,
                          let testURL = request.testURL,
                          let timeoutMilliseconds = request.timeoutMilliseconds
                    else {
                        throw PacketTunnelError.messageArgumentMissing(
                            "groupName/testURL/timeoutMilliseconds"
                        )
                    }
                    try await lifecycle.testProxyGroup(
                        groupName: groupName,
                        testURL: testURL,
                        timeoutMilliseconds: timeoutMilliseconds
                    )
                    response = Data("{\"ok\":true}".utf8)
                case .closeConnection:
                    guard let connectionID = request.connectionID else {
                        throw PacketTunnelError.messageArgumentMissing("connectionID")
                    }
                    try await lifecycle.closeConnection(connectionID: connectionID)
                    response = Data("{\"ok\":true}".utf8)
                case .trimMemory:
                    try await lifecycle.trimMemory()
                    response = Data("{\"ok\":true}".utf8)
                case .reload:
                    guard let generation = request.generation else {
                        throw PacketTunnelError.messageArgumentMissing("generation")
                    }
                    let loadedBundle = try loadCurrentRuntimeBundle()
                    guard loadedBundle.manifest.generation == generation else {
                        throw PacketTunnelError.generationMismatch(
                            expected: generation,
                            actual: loadedBundle.manifest.generation
                        )
                    }
                    try await lifecycle.reload(
                        configDirectory: loadedBundle.directoryURL.path,
                        configPath: loadedBundle.directoryURL
                            .appendingPathComponent("canonical.json")
                            .path
                    )
                    memoryMonitor?.updateGeneration(generation)
                    response = Data("{\"ok\":true}".utf8)
                }
                completion.call(response)
            } catch {
                completion.call(errorResponse(error.localizedDescription))
            }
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

    private func makeDataPath() throws -> PacketTunnelDataPath {
        do {
            return PacketTunnelDataPath(
                fileDescriptor: try locateTunnelFileDescriptor(),
                bridge: nil
            )
        } catch {
            let bridge = try PacketFlowBridge()
            return PacketTunnelDataPath(
                fileDescriptor: bridge.tunnelFileDescriptor,
                bridge: bridge
            )
        }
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

    private func errorResponse(_ message: String) -> Data {
        (try? JSONEncoder().encode(TunnelMessageErrorResponse(error: message)))
            ?? Data("{\"error\":\"Packet Tunnel 控制消息失败。\"}".utf8)
    }
}

private struct PacketTunnelDataPath: @unchecked Sendable {
    let fileDescriptor: Int32
    let bridge: PacketFlowBridge?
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

private final class MessageCompletion: @unchecked Sendable {
    private let closure: ((Data?) -> Void)?

    init(_ closure: ((Data?) -> Void)?) {
        self.closure = closure
    }

    func call(_ data: Data?) {
        closure?(data)
    }
}

private enum PacketTunnelError: LocalizedError {
    case appGroupUnavailable(String)
    case canonicalConfigurationMissing
    case generationMismatch(expected: String, actual: String)
    case invalidStack(String)
    case missingInfoValue(String)
    case messageArgumentMissing(String)
    case unsupportedMessageVersion(Int)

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
        case let .messageArgumentMissing(argument):
            "控制消息缺少参数：\(argument)"
        case let .unsupportedMessageVersion(version):
            "不支持的控制消息版本：\(version)"
        }
    }
}
