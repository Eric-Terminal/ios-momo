import Foundation
import MihomoKit
import Testing

@Test("指标 JSON 可读取运行协议栈并兼容缺少该字段的快照")
func decodeMetricsStack() throws {
    let data = Data("""
    {
      "state":"running","stack":"mips","mihomoVersion":"v1.19.34","goVersion":"go1.26.5",
      "memoryLimitBytes":35651584,"heapAllocBytes":0,"heapSysBytes":0,"stackInUseBytes":0,
      "rssBytes":0,"nextGCBytes":0,"numGC":0,"goroutines":0,"activeConnections":0,
      "uploadTotal":0,"downloadTotal":0,"mode":"rule"
    }
    """.utf8)
    let decoder = JSONDecoder()
    let snapshot = try decoder.decode(MihomoMetrics.self, from: data)
    #expect(snapshot.stack == "mips")
    var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    fields.removeValue(forKey: "stack")
    let legacyData = try JSONSerialization.data(withJSONObject: fields)
    let legacySnapshot = try decoder.decode(MihomoMetrics.self, from: legacyData)
    #expect(legacySnapshot.stack == nil)
}

@Test("Go 代理组 JSON 可被 Swift 模型严格解码")
func decodeProxyGroups() throws {
    let data = Data("""
    {"groups":[{"name":"节点选择","type":"Selector","now":"DIRECT","selectable":true,"hidden":false,"nodes":[{"name":"DIRECT","type":"Direct","alive":true,"delay":0}],"truncated":false}]}
    """.utf8)

    let snapshot = try JSONDecoder().decode(MihomoProxyGroupsSnapshot.self, from: data)
    #expect(snapshot.groups.first?.now == "DIRECT")
    #expect(snapshot.groups.first?.nodes.first?.type == "Direct")
}

@Test("Go 连接 JSON 的流量字段保持 64 位")
func decodeConnections() throws {
    let data = Data("""
    {"uploadTotal":4294967296,"downloadTotal":8589934592,"total":1,"truncated":false,"connections":[{"id":"id-1","network":"tcp","source":"127.0.0.1:1","destination":"example.com:443","uploadBytes":4294967296,"downloadBytes":8589934592,"startedAt":"2026-08-13T16:00:00+08:00","chains":["节点选择"]}]}
    """.utf8)

    let snapshot = try JSONDecoder().decode(MihomoConnectionsSnapshot.self, from: data)
    #expect(snapshot.connections.first?.uploadBytes == 4_294_967_296)
    #expect(snapshot.downloadTotal == 8_589_934_592)
}
