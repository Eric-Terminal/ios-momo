import Darwin
import Foundation

public enum ProcessMemoryFootprint {
    public static func current() throws -> UInt64 {
        var information = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &information) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(
                    mach_task_self_,
                    task_flavor_t(TASK_VM_INFO),
                    rebound,
                    &count
                )
            }
        }
        guard result == KERN_SUCCESS else {
            throw ProcessMemoryFootprintError.taskInfo(result)
        }
        return information.phys_footprint
    }
}

public enum ProcessMemoryFootprintError: LocalizedError, Equatable {
    case taskInfo(kern_return_t)

    public var errorDescription: String? {
        switch self {
        case let .taskInfo(code): "读取进程 phys_footprint 失败：\(code)"
        }
    }
}

public enum MemoryPressureAction: Equatable, Sendable {
    case none
    case trim
    case reduceSoftLimitAndTrim
    case terminate
}

public struct MemoryPressurePolicy: Sendable {
    public let budget: MemoryBudget

    public init(budget: MemoryBudget = .mobileDefault) {
        self.budget = budget
    }

    public func action(for footprintBytes: UInt64) -> MemoryPressureAction {
        switch budget.pressureLevel(for: footprintBytes) {
        case .normal: .none
        case .cleanup: .trim
        case .emergency: .reduceSoftLimitAndTrim
        case .exceeded: .terminate
        }
    }
}
