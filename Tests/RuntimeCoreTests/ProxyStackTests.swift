import Foundation
import RuntimeCore
import Testing

@Test("System 是默认的低内存协议栈")
func systemStackDescription() {
    #expect(ProxyStack.allCases == [.system, .mips, .mixed, .gvisor])
    #expect(ProxyStack.system.riskDescription.contains("内存占用最低"))
    #expect(!ProxyStack.system.hasHighMemoryRisk)
    #expect(ProxyStack.mixed.hasHighMemoryRisk)
    #expect(ProxyStack.mixed.riskDescription.contains("50 MiB"))
    #expect(ProxyStack.gvisor.hasHighMemoryRisk)
    #expect(ProxyStack.gvisor.riskDescription.contains("50 MiB"))
}

@Test("MIPS 以 mips 编解码并归类为低内存风险")
func mipsStackProperties() throws {
    let encoded = try JSONEncoder().encode(ProxyStack.mips)
    let decoded = try JSONDecoder().decode(ProxyStack.self, from: encoded)
    #expect(String(decoding: encoded, as: UTF8.self) == "\"mips\"")
    #expect(decoded == .mips)
    #expect(decoded.displayName == "MIPS")
    #expect(!decoded.hasHighMemoryRisk)
    #expect(decoded.riskDescription.contains("轻量用户态"))
    #expect(decoded.riskDescription.contains("低内存"))
}
