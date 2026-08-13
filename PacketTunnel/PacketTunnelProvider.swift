import Darwin
import MihomoKit
import Network
import NetworkExtension
import RuntimeCore
import TrafficInspectionCore
import TunnelCore

final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    private static let startupTimeoutSeconds = 20

    private let lifecycle = MihomoCoreLifecycle(backend: NativeMihomoBackend())
    private let stateLock = NSLock()
    private let networkMonitorQueue = DispatchQueue(label: "io.clashverge.network-monitor")
    private var memoryMonitor: PacketTunnelMemoryMonitor?
    private var packetFlowBridge: PacketFlowBridge?
    private var networkMonitor: NWPathMonitor?
    private var networkTransition = TunnelNetworkTransition()
    private var isTunnelRunning = false
    private var currentNetworkConfiguration: TunnelNetworkConfiguration?

    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let completion = StartCompletion(completionHandler)
        let requestedOptions = RequestedStartOptions(
            options,
            providerConfiguration: (protocolConfiguration as? NETunnelProviderProtocol)?
                .providerConfiguration
        )
        let watchdog = StartupWatchdog(
            timeoutSeconds: Self.startupTimeoutSeconds,
            completion: completion
        ) { [weak self] error in
            self?.cancelTunnelWithError(error)
        }
        watchdog.start()
        Task { [self, completion, requestedOptions, watchdog] in
            do {
                let loadedBundle = try loadCurrentRuntimeBundle()
                let request = try makeStartRequest(
                    options: requestedOptions,
                    loadedBundle: loadedBundle
                )
                let networkConfiguration = try loadNetworkConfiguration(from: loadedBundle)
                stateLock.withLock {
                    currentNetworkConfiguration = networkConfiguration
                }
                let appGroupContainer = loadedBundle.directoryURL
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                let inspectionConfiguration = try await TrafficInspectionStore(
                    appGroupContainerURL: appGroupContainer,
                    accessGroup: try requiredInfoValue(forKey: "KeychainAccessGroup")
                ).runtimeConfigurationData()
                let memoryMonitor = PacketTunnelMemoryMonitor(
                    lifecycle: lifecycle,
                    diagnosticURL: appGroupContainer
                        .appendingPathComponent("Diagnostics", isDirectory: true)
                        .appendingPathComponent("last-memory-termination.json"),
                    generation: request.generation,
                    stack: request.stack
                ) { [weak self, completion] error in
                    completion.call(error)
                    self?.cancelTunnelWithError(error)
                }
                memoryMonitor.start()
                self.memoryMonitor = memoryMonitor
                try await setTunnelNetworkSettings(
                    makeNetworkSettings(configuration: networkConfiguration)
                )
                try ensureStartupIsActive(completion)
                let dataPath = try makeDataPath()
                let configURL = loadedBundle.directoryURL.appendingPathComponent("canonical.json")
                try await lifecycle.start(
                    configuration: MihomoCoreStartConfiguration(
                        configDirectory: loadedBundle.directoryURL.path,
                        configPath: configURL.path,
                        stack: request.stack,
                        tunnelFileDescriptor: dataPath.fileDescriptor,
                        dataPath: dataPath.bridge == nil ? .directUTUN : .packetFlow,
                        mtu: UInt32(networkConfiguration.mtu),
                        inspectionConfiguration: inspectionConfiguration
                    )
                )
                try ensureStartupIsActive(completion)
                if let bridge = dataPath.bridge {
                    try bridge.start(packetFlow: packetFlow)
                    bridge.releaseCoreFileDescriptor()
                    packetFlowBridge = bridge
                }
                stateLock.withLock {
                    isTunnelRunning = true
                    networkTransition = TunnelNetworkTransition()
                }
                startNetworkMonitor()
                watchdog.cancel()
                completion.call(nil)
            } catch {
                watchdog.cancel()
                stopNetworkMonitor()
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
            stateLock.withLock {
                isTunnelRunning = false
                currentNetworkConfiguration = nil
            }
            reasserting = false
            stopNetworkMonitor()
            packetFlowBridge?.stop()
            packetFlowBridge = nil
            memoryMonitor?.stop()
            memoryMonitor = nil
            try? await lifecycle.stop()
            completion.call()
        }
    }

    override func sleep(completionHandler: @escaping () -> Void) {
        let completion = StopCompletion(completionHandler)
        Task { [self, completion] in
            try? await lifecycle.trimMemory()
            completion.call()
        }
    }

    override func wake() {
        let configuration = stateLock.withLock {
            isTunnelRunning ? currentNetworkConfiguration : nil
        }
        guard let configuration else { return }
        reasserting = true
        Task { [weak self] in
            guard let self else { return }
            do {
                try await setTunnelNetworkSettings(
                    makeNetworkSettings(configuration: configuration)
                )
                reasserting = false
            } catch {
                cancelTunnelWithError(error)
            }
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
                case .ruleProviders:
                    response = try await lifecycle.copyJSON(section: .ruleProviders)
                case .inspectionSessions:
                    response = try await lifecycle.copyJSON(
                        section: .inspectionSessions,
                        offset: request.offset ?? 0,
                        limit: request.limit ?? 100
                    )
                case .inspectionStatus:
                    response = try await lifecycle.copyJSON(section: .inspectionStatus)
                case .clearInspectionSessions:
                    try await lifecycle.clearInspectionSessions()
                    response = Data("{\"ok\":true}".utf8)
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
                case .closeAllConnections:
                    try await lifecycle.closeAllConnections()
                    response = Data("{\"ok\":true}".utf8)
                case .setMode:
                    guard let modeName = request.mode,
                          let mode = MihomoTunnelMode(rawValue: modeName)
                    else {
                        throw PacketTunnelError.messageArgumentMissing("mode")
                    }
                    try await lifecycle.setMode(mode)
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

    private func loadNetworkConfiguration(
        from loadedBundle: LoadedRuntimeBundle
    ) throws -> TunnelNetworkConfiguration {
        guard loadedBundle.manifest.files.contains(
            where: { $0.relativePath == "network-settings.json" }
        ) else {
            throw PacketTunnelError.networkConfigurationMissing
        }
        return try JSONDecoder().decode(
            TunnelNetworkConfiguration.self,
            from: Data(
                contentsOf: loadedBundle.directoryURL
                    .appendingPathComponent("network-settings.json")
            )
        )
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
        let stackName = options.stack
            ?? options.configuredStack
            ?? ProxyStack.system.rawValue
        guard let stack = ProxyStack(rawValue: stackName) else {
            throw PacketTunnelError.invalidStack(stackName)
        }
        return TunnelStartRequest(
            generation: loadedBundle.manifest.generation,
            stack: stack
        )
    }

    private func makeNetworkSettings(
        configuration: TunnelNetworkConfiguration
    ) throws -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(
            tunnelRemoteAddress: configuration.ipv4Address
        )

        let ipv4 = NEIPv4Settings(
            addresses: [configuration.ipv4Address],
            subnetMasks: [configuration.ipv4SubnetMask]
        )
        ipv4.includedRoutes = try configuration.includedIPv4Routes.map {
            NEIPv4Route(
                destinationAddress: $0.destination,
                subnetMask: try IPNetwork.ipv4SubnetMask(prefixLength: $0.prefixLength)
            )
        }
        ipv4.excludedRoutes = try configuration.excludedIPv4Routes.map {
            NEIPv4Route(
                destinationAddress: $0.destination,
                subnetMask: try IPNetwork.ipv4SubnetMask(prefixLength: $0.prefixLength)
            )
        }
        settings.ipv4Settings = ipv4

        if let ipv6Address = configuration.ipv6Address,
           let ipv6PrefixLength = configuration.ipv6PrefixLength
        {
            let ipv6 = NEIPv6Settings(
                addresses: [ipv6Address],
                networkPrefixLengths: [NSNumber(value: ipv6PrefixLength)]
            )
            ipv6.includedRoutes = configuration.includedIPv6Routes.map {
                NEIPv6Route(
                    destinationAddress: $0.destination,
                    networkPrefixLength: NSNumber(value: $0.prefixLength)
                )
            }
            ipv6.excludedRoutes = configuration.excludedIPv6Routes.map {
                NEIPv6Route(
                    destinationAddress: $0.destination,
                    networkPrefixLength: NSNumber(value: $0.prefixLength)
                )
            }
            settings.ipv6Settings = ipv6
        }

        if !configuration.dnsServers.isEmpty {
            let dns = NEDNSSettings(servers: configuration.dnsServers)
            dns.matchDomains = [""]
            settings.dnsSettings = dns
        }
        settings.mtu = NSNumber(value: configuration.mtu)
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

    private func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let identifier = path.availableInterfaces
                .filter { path.usesInterfaceType($0.type) }
                .map { "\($0.type):\($0.name)" }
                .sorted()
                .joined(separator: ",")
            self?.handleNetworkPath(
                isAvailable: path.status == .satisfied,
                pathIdentifier: identifier
            )
        }
        stateLock.withLock { networkMonitor = monitor }
        monitor.start(queue: networkMonitorQueue)
    }

    private func ensureStartupIsActive(_ completion: StartCompletion) throws {
        if completion.isCompleted {
            throw PacketTunnelError.startupCancelled
        }
    }

    private func stopNetworkMonitor() {
        let monitor = stateLock.withLock { () -> NWPathMonitor? in
            let monitor = networkMonitor
            networkMonitor = nil
            return monitor
        }
        monitor?.cancel()
    }

    private func handleNetworkPath(isAvailable: Bool, pathIdentifier: String) {
        let action = stateLock.withLock { () -> TunnelNetworkTransitionAction in
            guard isTunnelRunning else { return .none }
            return networkTransition.observe(
                isAvailable: isAvailable,
                pathIdentifier: pathIdentifier
            )
        }
        switch action {
        case .none:
            break
        case .markReasserting:
            reasserting = true
            Task { [lifecycle] in
                try? await lifecycle.trimMemory()
            }
        case .restoreNetworkSettings:
            let configuration = stateLock.withLock { currentNetworkConfiguration }
            guard let configuration else { return }
            reasserting = true
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await setTunnelNetworkSettings(
                        makeNetworkSettings(configuration: configuration)
                    )
                    reasserting = false
                } catch {
                    cancelTunnelWithError(error)
                }
            }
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
    let configuredStack: String?

    init(
        _ options: [String: NSObject]?,
        providerConfiguration: [String: Any]?
    ) {
        generation = (options?["generation"] as? NSString).map(String.init)
        stack = (options?["stack"] as? NSString).map(String.init)
        configuredStack = providerConfiguration?["stack"] as? String
    }
}

private final class StartCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private let closure: (Error?) -> Void
    private var completed = false

    init(_ closure: @escaping (Error?) -> Void) {
        self.closure = closure
    }

    var isCompleted: Bool {
        lock.withLock { completed }
    }

    @discardableResult
    func call(_ error: Error?) -> Bool {
        let shouldCall = lock.withLock { () -> Bool in
            guard !completed else { return false }
            completed = true
            return true
        }
        if shouldCall {
            closure(error)
        }
        return shouldCall
    }
}

private final class StartupWatchdog: @unchecked Sendable {
    private let timeoutSeconds: Int
    private let completion: StartCompletion
    private let cancelTunnel: @Sendable (Error) -> Void
    private let queue = DispatchQueue(label: "io.clashverge.startup-watchdog")
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?

    init(
        timeoutSeconds: Int,
        completion: StartCompletion,
        cancelTunnel: @escaping @Sendable (Error) -> Void
    ) {
        self.timeoutSeconds = timeoutSeconds
        self.completion = completion
        self.cancelTunnel = cancelTunnel
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(timeoutSeconds))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let error = PacketTunnelError.startupTimedOut(timeoutSeconds)
            if completion.call(error) {
                cancelTunnel(error)
            }
            cancel()
        }
        lock.withLock { self.timer = timer }
        timer.resume()
    }

    func cancel() {
        let timer = lock.withLock { () -> DispatchSourceTimer? in
            let timer = self.timer
            self.timer = nil
            return timer
        }
        timer?.cancel()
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
    case networkConfigurationMissing
    case startupCancelled
    case startupTimedOut(Int)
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
        case .networkConfigurationMissing:
            "当前运行配置缺少 network-settings.json。"
        case .startupCancelled:
            "Packet Tunnel 启动已取消。"
        case let .startupTimedOut(seconds):
            "Packet Tunnel 在 \(seconds) 秒内没有完成启动，已取消本次连接。"
        case let .unsupportedMessageVersion(version):
            "不支持的控制消息版本：\(version)"
        }
    }
}
