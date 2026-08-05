import Testing
import Foundation
@testable import CodexIsland

@Suite("Codex JSON-RPC framing")
struct CodexNDJSONDecoderTests {
    @Test("decodes frames split across reads")
    func decodesFramesSplitAcrossReads() throws {
        var decoder = CodexNDJSONDecoder()
        let first = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"res".utf8)
        let second = Data("ult\":{\"ok\":true}}\n{\"jsonrpc\":\"2.0\",\"method\":\"tick\"}\n".utf8)

        #expect(decoder.append(first).isEmpty)
        #expect(decoder.hasPartialFrame)

        let messages = decoder.append(second)
        #expect(messages.count == 2)
        #expect(messages[0]["id"] as? Int == 1)
        #expect(messages[0]["result"] as? [String: Bool] == ["ok": true])
        #expect(messages[1]["method"] as? String == "tick")
        #expect(!decoder.hasPartialFrame)
    }

    @Test("ignores empty lines")
    func ignoresEmptyLinesAndKeepsFollowingFrame() {
        var decoder = CodexNDJSONDecoder()
        let messages = decoder.append(Data("\n{\"id\":3}\n\n".utf8))
        #expect(messages.count == 1)
        #expect(messages[0]["id"] as? Int == 3)
    }
}
