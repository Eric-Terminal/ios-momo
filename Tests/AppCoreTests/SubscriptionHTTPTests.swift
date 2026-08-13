import AppCore
import Foundation
import Testing

@Test("订阅请求携带 ETag 与 Last-Modified 条件头")
func subscriptionConditionalRequest() throws {
    let request = try SubscriptionHTTP.makeRequest(
        url: try #require(URL(string: "https://example.com/config.yaml")),
        validators: SubscriptionValidators(
            entityTag: "\"revision-7\"",
            lastModified: "Wed, 12 Aug 2026 08:00:00 GMT"
        )
    )

    #expect(request.value(forHTTPHeaderField: "If-None-Match") == "\"revision-7\"")
    #expect(request.value(forHTTPHeaderField: "If-Modified-Since") == "Wed, 12 Aug 2026 08:00:00 GMT")
    #expect(request.timeoutInterval == 30)
}

@Test("订阅响应区分未修改与新内容")
func interpretSubscriptionResponse() throws {
    let url = try #require(URL(string: "https://example.com/config.yaml"))
    let notModified = try #require(
        HTTPURLResponse(url: url, statusCode: 304, httpVersion: nil, headerFields: nil)
    )
    #expect(try SubscriptionHTTP.interpret(data: Data(), response: notModified) == .notModified)

    let updated = try #require(
        HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["ETag": "revision-8"]
        )
    )
    #expect(
        try SubscriptionHTTP.interpret(data: Data("rules: []".utf8), response: updated)
            == .updated(
                sourceYAML: "rules: []",
                validators: SubscriptionValidators(entityTag: "revision-8")
            )
    )
}

@Test("订阅定时刷新只在间隔到期后触发")
func profileRefreshDueDate() {
    let now = Date(timeIntervalSince1970: 10_000)
    let profile = ConfigurationProfile(
        name: "远程配置",
        sourceKind: .remote,
        lastRefreshedAt: now.addingTimeInterval(-3_601),
        refreshIntervalMinutes: 60
    )

    #expect(profile.needsRefresh(at: now))
    #expect(!profile.needsRefresh(at: now.addingTimeInterval(-2)))
    #expect(profile.nextRefreshDate == now.addingTimeInterval(-1))
}
