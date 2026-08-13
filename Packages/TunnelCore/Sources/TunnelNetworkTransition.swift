public enum TunnelNetworkTransitionAction: Equatable, Sendable {
    case none
    case markReasserting
    case restoreNetworkSettings
}

public struct TunnelNetworkTransition: Sendable {
    private enum State: Sendable {
        case unknown
        case available
        case unavailable
    }

    private var state = State.unknown
    private var pathIdentifier: String?

    public init() {}

    public mutating func observe(
        isAvailable: Bool,
        pathIdentifier: String? = nil
    ) -> TunnelNetworkTransitionAction {
        let nextState: State = isAvailable ? .available : .unavailable
        defer {
            state = nextState
            self.pathIdentifier = isAvailable ? pathIdentifier : nil
        }

        switch (state, nextState) {
        case (.unknown, .unavailable), (.available, .unavailable):
            return .markReasserting
        case (.unavailable, .available):
            return .restoreNetworkSettings
        case (.available, .available)
            where pathIdentifier != nil && pathIdentifier != self.pathIdentifier:
            return .restoreNetworkSettings
        default:
            return .none
        }
    }
}
