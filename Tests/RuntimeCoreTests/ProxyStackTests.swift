import RuntimeCore
import Testing

@Test("System 是默认的低内存协议栈")
func systemStackDescription() {
    #expect(ProxyStack.allCases.first == .system)
    #expect(ProxyStack.system.riskDescription.contains("内存占用最低"))
    #expect(ProxyStack.gvisor.riskDescription.contains("50 MiB"))
}
