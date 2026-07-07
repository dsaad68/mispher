@testable import Mispher
import Testing

/// `TranslationClient`'s pure helpers: the output-token estimate (whose old
/// 1-token-per-input-char cap silently truncated long/CJK translations) and response cleanup.
struct TranslationClientTests {
    @Test func maxTokensGivesShortUtterancesHeadroom() {
        #expect(TranslationClient.maxTokens(for: "hi") == 256)
    }

    @Test func maxTokensScalesAtTwoPerCharacter() {
        let text = String(repeating: "x", count: 300)
        #expect(TranslationClient.maxTokens(for: text) == 600)
    }

    @Test func maxTokensIsCapped() {
        let text = String(repeating: "x", count: 10000)
        #expect(TranslationClient.maxTokens(for: text) == 4096)
    }

    @Test func cleanTrimsAndDropsTrailingEndToken() {
        #expect(TranslationClient.clean("  Bonjour le monde <|im_end|>") == "Bonjour le monde")
        #expect(TranslationClient.clean("\nHallo\n") == "Hallo")
    }
}
