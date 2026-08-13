import Foundation
import Testing
import TrafficInspectionCore

@Test("Surge Module 编译为有序重写规则")
func surgeModuleCompilation() throws {
    let script = """
    const headers = $response.headers;
    headers["X-Script"] = "yes";
    $done({ headers });
    """
    let module = """
    #!name=接口调试
    #!desc=验证重写流水线

    [MITM]
    hostname = -bank.example.com, api.example.com, *.example.net

    [URL Rewrite]
    ^https://api\\.example\\.com/v1 https://api.example.com/v2 header
    ^https://api\\.example\\.com/old https://api.example.com/new 307

    [Header Rewrite]
    http-request ^https://api\\.example\\.com header-add X-Debug 1
    http-response ^https://api\\.example\\.com header-del ETag
    http-response ^https://api\\.example\\.com header-replace-regex Server old new

    [Body Rewrite]
    http-response ^https://api\\.example\\.com "\\\"vip\\\":false" "\\\"vip\\\":true"

    [Map Local]
    ^https://api\\.example\\.com/mock data-type=text data="{}" status-code=201 header="Content-Type:application/json|X-Mock:1"

    [Script]
    response-script = type=http-response, pattern=^https://api\\.example\\.com, requires-body=false, script-text-base64=\(Data(script.utf8).base64EncodedString())
    """

    let result = SurgeModuleCompiler.compile(module, groupID: "test-group")
    #expect(result.name == "接口调试")
    #expect(result.summary == "验证重写流水线")
    #expect(result.includedDomains == ["api.example.com", "*.example.net"])
    #expect(result.excludedDomains == ["bank.example.com"])
    #expect(result.rules.map(\.kind) == [
        .url, .url, .requestHeader, .responseHeader, .responseHeader,
        .responseBody, .mock, .responseScript,
    ])
    #expect(result.diagnostics.isEmpty)
    #expect(result.rules.last?.script == script)
    #expect(result.rules.first?.id.hasPrefix("test-group:") == true)
}

@Test("Module 不支持项会产生可见诊断")
func moduleDiagnosticsAreVisible() {
    let module = """
    [General]
    loglevel = notify
    [URL Rewrite]
    [ invalid _ header
    [Map Local]
    ^https://example\\.com data-type=file data="secret.json"
    [Script]
    remote = type=http-response,pattern=^https://example\\.com,script-path=https://example.com/rewrite.js
    """
    let result = SurgeModuleCompiler.compile(module)
    #expect(result.diagnostics.contains { $0.severity == .warning && $0.message.contains("[General]") })
    #expect(result.diagnostics.filter { $0.severity == .error }.count == 3)
}

@Test("Module 参数模板不会被静默误译")
func moduleArgumentsRequireExpansion() {
    let result = SurgeModuleCompiler.compile("""
    #!arguments=host:api.example.com
    [Header Rewrite]
    http-request ^https://%host%/ header-add X-Test 1
    """)
    #expect(result.diagnostics.contains {
        $0.severity == .error && $0.message.contains("#!arguments")
    })
}

@Test("解密范围支持 Surge 主机名通配符")
func inspectionPolicySupportsSurgeWildcards() {
    let policy = TrafficInspectionPolicy(
        enabled: true,
        includedDomains: ["*google.com", "api?.example.net"]
    )
    #expect(policy.matches(host: "mail.google.com"))
    #expect(policy.matches(host: "api1.example.net"))
    #expect(!policy.matches(host: "api12.example.net"))
}

@Test("Module 拒绝会放大运行时内存的字段")
func moduleRejectsOversizedRewriteFields() {
    let oversized = String(repeating: "x", count: 64 * 1_024 + 1)
    let result = SurgeModuleCompiler.compile("""
    [Header Rewrite]
    http-request ^http://example\\.com header-add X-Test "\(oversized)"
    """)
    #expect(result.rules.isEmpty)
    #expect(result.diagnostics.contains { $0.severity == .error && $0.message.contains("64 KiB") })
}

@Test("重写组运行参数受移动端内存边界约束")
func rewriteRuntimeLimitsAreClamped() {
    let configuration = TrafficRewriteRuntimeConfiguration(
        groups: [],
        maximumBodyBytes: 20_000_000,
        totalBufferBytes: 100_000_000,
        scriptTimeoutMilliseconds: 5_000
    )
    #expect(configuration.maximumBodyBytes == 1_048_576)
    #expect(configuration.totalBufferBytes == 4 * 1_048_576)
    #expect(configuration.scriptTimeoutMilliseconds == 1_000)
}

@Test("HTTPS 重写组只在需要 CA 时读取私钥")
func rewriteRuntimeLoadsAuthorityOnlyForHTTPSGroups() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let secrets = RewriteMemorySecretStore()
    let store = TrafficInspectionStore(
        appGroupContainerURL: root,
        accessGroup: "group.test.rewrite",
        secrets: secrets
    )
    _ = try await store.generateAuthority()

    let source = """
    #!name=重写
    [MITM]
    hostname = api.example.com
    [Header Rewrite]
    http-request ^https://api\\.example\\.com header-add X-Test 1
    """
    let compilation = SurgeModuleCompiler.compile(source, groupID: "rewrite")
    try await store.saveRewriteGroups([
        TrafficRewriteGroup(
            id: "rewrite",
            name: compilation.name,
            enabled: true,
            source: source,
            includedDomains: compilation.includedDomains,
            excludedDomains: compilation.excludedDomains,
            rules: compilation.rules,
            diagnostics: compilation.diagnostics
        ),
    ])

    let data = try await store.runtimeConfigurationData()
    let configuration = try JSONDecoder().decode(
        TrafficInspectionRuntimeConfiguration.self,
        from: data
    )
    #expect(configuration.rewrite.enabled)
    #expect(configuration.caPrivateKeyDER != nil)
    #expect(secrets.loadCount == 1)
}

private final class RewriteMemorySecretStore: TrafficInspectionSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?
    private var loads = 0

    var loadCount: Int { lock.withLock { loads } }

    func savePrivateKey(_ data: Data, accessGroup: String) {
        lock.withLock { value = data }
    }

    func loadPrivateKey(accessGroup: String) -> Data? {
        lock.withLock {
            loads += 1
            return value
        }
    }

    func deletePrivateKey(accessGroup: String) {
        lock.withLock { value = nil }
    }
}
