import Testing
import TunnelCore

@Test("扩展内存预算按阈值升级")
func memoryPressureLevels() {
    let mebibyte = UInt64(1_048_576)
    let budget = MemoryBudget.mobileDefault

    #expect(budget.pressureLevel(for: 39 * mebibyte) == .normal)
    #expect(budget.pressureLevel(for: 40 * mebibyte) == .cleanup)
    #expect(budget.pressureLevel(for: 45 * mebibyte) == .emergency)
    #expect(budget.pressureLevel(for: 50 * mebibyte) == .exceeded)
}
