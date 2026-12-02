import AppCore
import Foundation
import Testing

@Test("YAML、深度 Merge 与 Script 按顺序生成规范 JSON")
func compileEnhancementChain() throws {
    let source = """
    Mode: rule
    nested:
      keep: true
      winner: source
    rules: &baseRules
      - MATCH,DIRECT
    copied-rules: *baseRules
    """
    let merge = """
    nested:
      winner: merge
    dns:
      enable: true
    """
    let script = """
    function main(config, profileName) {
      config.nested.winner = "script";
      config["profile-name"] = profileName;
      console.info(config.nested);
      return config;
    }
    """

    let result = try ConfigurationCompiler().compile(
        sourceYAML: source,
        profileName: "测试配置",
        enhancements: [
            ConfigurationEnhancement(name: "本地增强", mergeYAML: merge, script: script),
        ]
    )
    let object = try #require(
        JSONSerialization.jsonObject(with: result.canonicalJSON) as? [String: Any]
    )
    let nested = try #require(object["nested"] as? [String: Any])
    #expect(object["mode"] as? String == "rule")
    #expect(nested["keep"] as? Bool == true)
    #expect(nested["winner"] as? String == "script")
    #expect(object["profile-name"] as? String == "测试配置")
    #expect((object["copied-rules"] as? [String]) == ["MATCH,DIRECT"])
    #expect(result.scriptLogs.count == 1)
}

@Test("Merge 数组采用 Clash Verge 的整段替换语义")
func mergeReplacesSequence() throws {
    let result = try ConfigurationCompiler().compile(
        sourceYAML: "rules: [A, B]",
        profileName: "测试配置",
        enhancements: [
            ConfigurationEnhancement(name: "Merge", mergeYAML: "rules: [C]"),
        ]
    )
    let object = try #require(
        JSONSerialization.jsonObject(with: result.canonicalJSON) as? [String: Any]
    )
    #expect(object["rules"] as? [String] == ["C"])
}

@Test("规范化 JSON 保留配置中的 MIPS 协议栈")
func preserveMIPSTunnelStack() throws {
    let result = try ConfigurationCompiler().compile(
        sourceYAML: "tun: {stack: mips}",
        profileName: "测试配置"
    )
    let root = try #require(
        JSONSerialization.jsonObject(with: result.canonicalJSON) as? [String: Any]
    )
    let tun = try #require(root["tun"] as? [String: Any])
    #expect(tun["stack"] as? String == "mips")
}

@Test("配置根数组会在进入 Core 前被拒绝")
func rejectSequenceRoot() {
    #expect(throws: ConfigurationCompilerError.rootMustBeMapping) {
        try ConfigurationCompiler().compile(
            sourceYAML: "- one\n- two",
            profileName: "错误配置"
        )
    }
}

@Test("Script 必须返回对象")
func rejectInvalidScriptResult() {
    #expect(throws: ConfigurationCompilerError.self) {
        try ConfigurationCompiler().compile(
            sourceYAML: "rules: [MATCH,DIRECT]",
            profileName: "错误脚本",
            enhancements: [
                ConfigurationEnhancement(
                    name: "Script",
                    script: "function main(config) { return 42; }"
                ),
            ]
        )
    }
}

@Test("Script 无限循环会被 JavaScriptCore 硬时限终止")
func terminateInfiniteScript() {
    #expect(throws: ConfigurationCompilerError.self) {
        try ConfigurationCompiler().compile(
            sourceYAML: "rules: [MATCH,DIRECT]",
            profileName: "超时脚本",
            enhancements: [
                ConfigurationEnhancement(
                    name: "Script",
                    script: "function main(config) { while (true) {} }"
                ),
            ]
        )
    }
}

@Test("人工兼容语料保留常用协议、组、DNS、Sniffer 与规则顺序")
func compileRepresentativeCompatibilityFixture() throws {
    let fixtureURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("CompatibilityFixtures/representative.yaml")
    let source = try String(contentsOf: fixtureURL, encoding: .utf8)
    let result = try ConfigurationCompiler().compile(
        sourceYAML: source,
        profileName: "人工兼容语料"
    )
    let root = try #require(
        JSONSerialization.jsonObject(with: result.canonicalJSON) as? [String: Any]
    )
    let proxies = try #require(root["proxies"] as? [[String: Any]])
    let proxyTypes = Set(proxies.compactMap { $0["type"] as? String })
    let groups = try #require(root["proxy-groups"] as? [[String: Any]])
    let sniffer = try #require(root["sniffer"] as? [String: Any])
    let sniff = try #require(sniffer["sniff"] as? [String: Any])
    let httpSniff = try #require(sniff["HTTP"] as? [String: Any])

    #expect(proxyTypes == ["ss", "vmess", "vless", "trojan", "hysteria2", "tuic", "ssr"])
    #expect(groups.first?["name"] as? String == "节点选择")
    #expect(root["dns"] != nil)
    #expect(httpSniff["ports"] as? [String] == ["80", "8080-8880"])
    #expect(
        root["rules"] as? [String]
            == ["DOMAIN-SUFFIX,example.invalid,节点选择", "MATCH,DIRECT"]
    )
}
