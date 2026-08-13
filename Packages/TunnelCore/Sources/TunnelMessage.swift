import Foundation

public enum TunnelMessageCommand: String, Codable, Sendable {
    case metrics
    case proxies
    case connections
    case rules
    case logs
    case selectProxy
    case testProxy
    case testProxyGroup
    case closeConnection
    case closeAllConnections
    case setMode
    case trimMemory
    case reload
    case ruleProviders
    case inspectionSessions
    case inspectionStatus
    case clearInspectionSessions
}

public struct TunnelMessageRequest: Codable, Equatable, Sendable {
    public static let currentVersion = 3

    public let version: Int
    public let command: TunnelMessageCommand
    public let offset: Int32?
    public let limit: Int32?
    public let groupName: String?
    public let proxyName: String?
    public let connectionID: String?
    public let generation: String?
    public let testURL: String?
    public let timeoutMilliseconds: Int32?
    public let mode: String?

    public init(
        version: Int = Self.currentVersion,
        command: TunnelMessageCommand,
        offset: Int32? = nil,
        limit: Int32? = nil,
        groupName: String? = nil,
        proxyName: String? = nil,
        connectionID: String? = nil,
        generation: String? = nil,
        testURL: String? = nil,
        timeoutMilliseconds: Int32? = nil,
        mode: String? = nil
    ) {
        self.version = version
        self.command = command
        self.offset = offset
        self.limit = limit
        self.groupName = groupName
        self.proxyName = proxyName
        self.connectionID = connectionID
        self.generation = generation
        self.testURL = testURL
        self.timeoutMilliseconds = timeoutMilliseconds
        self.mode = mode
    }
}

public struct TunnelMessageErrorResponse: Codable, Equatable, Sendable {
    public let error: String

    public init(error: String) {
        self.error = error
    }
}
