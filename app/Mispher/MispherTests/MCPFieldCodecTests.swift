@testable import Mispher
import Testing

/// The MCP server editor's text <-> model codecs. Their normalization (drop separator-less
/// lines, trim, sort) is what made per-keystroke parsing un-typeable; now that they only run
/// on commit, pin down exactly what a committed draft turns into.
struct MCPFieldCodecTests {
    @Test func splitLinesTrimsAndDropsEmpties() {
        #expect(MCPFieldCodec.splitLines("  --port 8080  \n\n -v \n") == ["--port 8080", "-v"])
        #expect(MCPFieldCodec.splitLines("") == [])
    }

    @Test func parsePairsSplitsOnFirstSeparatorOnly() {
        // A value containing the separator (a Bearer token with colons) must stay intact.
        let pairs = MCPFieldCodec.parsePairs("Authorization: Bearer a:b:c", separator: ":")
        #expect(pairs == ["Authorization": "Bearer a:b:c"])
    }

    @Test func parsePairsDropsSeparatorLessAndEmptyKeyLines() {
        let pairs = MCPFieldCodec.parsePairs("API_KEY\n=orphan\nHOST=localhost\n", separator: "=")
        #expect(pairs == ["HOST": "localhost"])
    }

    @Test func parsePairsTrimsKeysAndValues() {
        let pairs = MCPFieldCodec.parsePairs("  KEY  =  value  ", separator: "=")
        #expect(pairs == ["KEY": "value"])
    }

    @Test func formatPairsSortsByKey() {
        let text = MCPFieldCodec.formatPairs(["B": "2", "A": "1"], joiner: "=")
        #expect(text == "A=1\nB=2")
    }

    @Test func pairsRoundTrip() {
        let original = ["HOST": "localhost", "TOKEN": "x=y"]
        let text = MCPFieldCodec.formatPairs(original, joiner: "=")
        // "x=y" survives because parsing splits on the FIRST separator only.
        #expect(MCPFieldCodec.parsePairs(text, separator: "=") == original)
    }

    @Test func linesRoundTrip() {
        let original = ["--port 8080", "-v"]
        #expect(MCPFieldCodec.splitLines(original.joined(separator: "\n")) == original)
    }
}
