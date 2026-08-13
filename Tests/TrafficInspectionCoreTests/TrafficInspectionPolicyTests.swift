import Testing
import TrafficInspectionCore

@Test("域名允许列表和排除列表按最小权限匹配")
func domainPolicyMatching() {
    let policy = TrafficInspectionPolicy(
        enabled: true,
        includedDomains: ["example.com", "*.example.net", ".example.org"],
        excludedDomains: ["private.example.net"]
    )

    #expect(policy.matches(host: "example.com"))
    #expect(!policy.matches(host: "www.example.com"))
    #expect(policy.matches(host: "api.example.net"))
    #expect(!policy.matches(host: "example.net"))
    #expect(!policy.matches(host: "private.example.net"))
    #expect(policy.matches(host: "example.org"))
    #expect(policy.matches(host: "cdn.example.org"))
    #expect(!policy.matches(host: "unrelated.invalid"))
}

@Test("正文和磁盘上限不能突破移动端边界")
func policyLimitsAreClamped() {
    let policy = TrafficInspectionPolicy(
        maximumBodyBytes: 10_000_000,
        maximumStorageBytes: 1
    )
    #expect(policy.maximumBodyBytes == 1_048_576)
    #expect(policy.maximumStorageBytes == 1_048_576)
}
