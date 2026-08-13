import AppCore
import Testing

@Test("诊断导出会移除 URL、凭据和 IP 地址")
func redactSensitiveDiagnostics() {
    let source = """
    download https://user:pass@example.com/subscription/token?auth=secret
    password: top-secret uuid=12345678-1234-1234-1234-123456789abc
    dial 192.0.2.10:443 through 2001:db8::1
    fallback api.internal.example:443
    """

    let result = DiagnosticRedactor.redact(source)

    #expect(!result.contains("user"))
    #expect(!result.contains("top-secret"))
    #expect(!result.contains("12345678"))
    #expect(!result.contains("192.0.2.10"))
    #expect(!result.contains("2001:db8::1"))
    #expect(!result.contains("api.internal.example"))
    #expect(result.contains("已脱敏"))
}
