import Foundation

public struct MihomoMetrics: Codable, Equatable, Sendable {
    public let state: String
    public let stack: String?
    public let mihomoVersion: String
    public let goVersion: String
    public let memoryLimitBytes: Int64
    public let heapAllocBytes: UInt64
    public let heapSysBytes: UInt64
    public let stackInUseBytes: UInt64
    public let rssBytes: UInt64
    public let physicalFootprintBytes: UInt64?
    public let dataPath: String?
    public let bridgePacketsToCore: UInt64?
    public let bridgePacketsToFlow: UInt64?
    public let bridgeDroppedToCore: UInt64?
    public let bridgeDroppedToFlow: UInt64?
    public let nextGCBytes: UInt64
    public let numGC: UInt32
    public let goroutines: Int
    public let activeConnections: Int
    public let uploadTotal: Int64
    public let downloadTotal: Int64
    public let mode: String
}

public enum MihomoTunnelMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case rule
    case global
    case direct

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .rule: "规则"
        case .global: "全局"
        case .direct: "直连"
        }
    }
}

public struct MihomoProxyGroupsSnapshot: Codable, Equatable, Sendable {
    public let groups: [MihomoProxyGroup]
}

public struct MihomoProxyGroup: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }

    public let name: String
    public let type: String
    public let now: String
    public let selectable: Bool
    public let hidden: Bool
    public let icon: String?
    public let nodes: [MihomoProxyNode]
    public let truncated: Bool
}

public struct MihomoProxyNode: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }

    public let name: String
    public let type: String
    public let alive: Bool
    public let delay: UInt16
}

public struct MihomoDelayTestResult: Codable, Equatable, Sendable {
    public let delay: UInt16

    public init(delay: UInt16) {
        self.delay = delay
    }
}

public struct MihomoConnectionsSnapshot: Codable, Equatable, Sendable {
    public let uploadTotal: Int64
    public let downloadTotal: Int64
    public let total: Int
    public let truncated: Bool
    public let connections: [MihomoConnection]

    public init(
        uploadTotal: Int64,
        downloadTotal: Int64,
        total: Int,
        truncated: Bool,
        connections: [MihomoConnection]
    ) {
        self.uploadTotal = uploadTotal
        self.downloadTotal = downloadTotal
        self.total = total
        self.truncated = truncated
        self.connections = connections
    }
}

public struct MihomoConnection: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let network: String
    public let source: String
    public let destination: String
    public let host: String?
    public let process: String?
    public let uploadBytes: Int64
    public let downloadBytes: Int64
    public let startedAt: String
    public let chains: [String]
    public let rule: String?
    public let rulePayload: String?
}

public struct MihomoRulesPage: Codable, Equatable, Sendable {
    public let total: Int
    public let offset: Int
    public let rules: [MihomoRule]

    public init(total: Int, offset: Int, rules: [MihomoRule]) {
        self.total = total
        self.offset = offset
        self.rules = rules
    }
}

public struct MihomoRule: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { index }

    public let index: Int
    public let type: String
    public let payload: String
    public let outbound: String
}

public struct MihomoRuleProvidersSnapshot: Codable, Equatable, Sendable {
    public let providers: [MihomoRuleProvider]

    public init(providers: [MihomoRuleProvider]) {
        self.providers = providers
    }
}

public struct MihomoRuleProvider: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }

    public let name: String
    public let vehicleType: String
    public let behavior: String
    public let count: Int
}

public struct MihomoLogsPage: Codable, Equatable, Sendable {
    public let total: Int
    public let offset: Int
    public let logs: [MihomoLogEntry]

    public init(total: Int, offset: Int, logs: [MihomoLogEntry]) {
        self.total = total
        self.offset = offset
        self.logs = logs
    }
}

public struct MihomoLogEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(timestamp)-\(level)-\(message)" }

    public let timestamp: String
    public let level: String
    public let message: String
}
