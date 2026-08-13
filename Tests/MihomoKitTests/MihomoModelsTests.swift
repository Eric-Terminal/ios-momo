import Foundation
import MihomoKit
import Testing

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
