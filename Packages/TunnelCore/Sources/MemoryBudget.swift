import Foundation

public struct MemoryBudget: Equatable, Sendable {
    public static let mobileDefault = MemoryBudget(
        normalTargetBytes: 32 * 1_048_576,
        goSoftLimitBytes: 34 * 1_048_576,
        cleanupThresholdBytes: 40 * 1_048_576,
        emergencyThresholdBytes: 45 * 1_048_576,
        hardLimitBytes: 50 * 1_048_576
    )

    public let normalTargetBytes: UInt64
    public let goSoftLimitBytes: UInt64
    public let cleanupThresholdBytes: UInt64
    public let emergencyThresholdBytes: UInt64
    public let hardLimitBytes: UInt64

    public init(
        normalTargetBytes: UInt64,
        goSoftLimitBytes: UInt64,
        cleanupThresholdBytes: UInt64,
        emergencyThresholdBytes: UInt64,
        hardLimitBytes: UInt64
    ) {
        precondition(normalTargetBytes <= goSoftLimitBytes)
        precondition(goSoftLimitBytes <= cleanupThresholdBytes)
        precondition(cleanupThresholdBytes <= emergencyThresholdBytes)
        precondition(emergencyThresholdBytes <= hardLimitBytes)
        self.normalTargetBytes = normalTargetBytes
        self.goSoftLimitBytes = goSoftLimitBytes
        self.cleanupThresholdBytes = cleanupThresholdBytes
        self.emergencyThresholdBytes = emergencyThresholdBytes
        self.hardLimitBytes = hardLimitBytes
    }

    public func pressureLevel(for footprintBytes: UInt64) -> MemoryPressureLevel {
        switch footprintBytes {
        case hardLimitBytes...: .exceeded
        case emergencyThresholdBytes..<hardLimitBytes: .emergency
        case cleanupThresholdBytes..<emergencyThresholdBytes: .cleanup
        default: .normal
        }
    }
}

public enum MemoryPressureLevel: Int, Comparable, Sendable {
    case normal
    case cleanup
    case emergency
    case exceeded

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
