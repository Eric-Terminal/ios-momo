import Foundation
import Testing
import TunnelCore

@Test("控制消息版本与分页参数可往返")
func tunnelMessageRoundTrip() throws {
    let request = TunnelMessageRequest(
        command: .rules,
        offset: 200,
        limit: 100,
        generation: "generation-2",
        testURL: "https://example.com/generate_204",
        timeoutMilliseconds: 5_000,
        mode: "rule"
    )
    let data = try JSONEncoder().encode(request)

    #expect(try JSONDecoder().decode(TunnelMessageRequest.self, from: data) == request)
    #expect(request.version == TunnelMessageRequest.currentVersion)
    #expect(request.mode == "rule")
}
