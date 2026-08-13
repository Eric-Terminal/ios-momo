import Testing
import TunnelCore

@Test("Darwin phys_footprint 可读取")
func currentProcessFootprint() throws {
    #expect(try ProcessMemoryFootprint.current() > 0)
}

@Test("内存动作遵守 40、45、50 MiB 边界")
func memoryPressureActions() {
    let mebibyte = UInt64(1_048_576)
    let policy = MemoryPressurePolicy()

    #expect(policy.action(for: 39 * mebibyte) == .none)
    #expect(policy.action(for: 40 * mebibyte) == .trim)
    #expect(policy.action(for: 45 * mebibyte) == .reduceSoftLimitAndTrim)
    #expect(policy.action(for: 50 * mebibyte) == .terminate)
}
