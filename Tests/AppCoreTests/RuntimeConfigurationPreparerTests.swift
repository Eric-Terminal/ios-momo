import AppCore
import Foundation
import RuntimeCore
import Testing

@Test("HTTP Provider 在主进程下载并改写为 generation 本地文件")
func localizeRemoteProviders() async throws {
    let configuration: [String: Any] = [
        "proxy-providers": [
            "机场节点": [
                "type": "http",
                "url": "https://example.com/proxy.yaml",
                "interval": 3_600,
                "health-check": ["enable": true],
            ],
        ],
        "rule-providers": [
            "隐私规则": [
                "type": "http",
                "url": "https://example.com/rule.mrs",
                "format": "mrs",
            ],
            "内联规则": ["type": "inline", "payload": ["DOMAIN,example.com"]],
        ],
        "rules": ["MATCH,DIRECT"],
    ]
    let sessionConfiguration = URLSessionConfiguration.ephemeral
    sessionConfiguration.protocolClasses = [ProviderURLProtocol.self]
    let session = URLSession(configuration: sessionConfiguration)

    let prepared = try await RuntimeConfigurationPreparer.prepare(
        canonicalJSON: JSONSerialization.data(withJSONObject: configuration),
        session: session
    )
    let output = try #require(
        JSONSerialization.jsonObject(with: prepared.canonicalJSON) as? [String: Any]
    )
    let proxyProviders = try #require(output["proxy-providers"] as? [String: Any])
    let proxy = try #require(proxyProviders["机场节点"] as? [String: Any])
    #expect(proxy["type"] as? String == "file")
    #expect(proxy["url"] == nil)
    #expect(proxy["interval"] == nil)
    #expect((proxy["path"] as? String)?.hasPrefix("./resources/") == true)
    #expect(proxy["health-check"] != nil)

    let ruleProviders = try #require(output["rule-providers"] as? [String: Any])
    let rule = try #require(ruleProviders["隐私规则"] as? [String: Any])
    #expect((rule["path"] as? String)?.hasSuffix(".mrs") == true)
    #expect(ruleProviders["内联规则"] != nil)
    #expect(prepared.resources.count == 2)
    #expect(prepared.resources.contains { $0.data == Data("proxies: []".utf8) })
    #expect(prepared.resources.contains { $0.data == Data([0x4d, 0x52, 0x53]) })
}

private final class ProviderURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "example.com"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: 200,
                  httpVersion: nil,
                  headerFields: nil
              )
        else {
            return
        }
        let data = url.pathExtension == "mrs"
            ? Data([0x4d, 0x52, 0x53])
            : Data("proxies: []".utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
