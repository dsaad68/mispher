import Foundation

/// `UserDefaults`-backed persistence for the view model's custom dictionary. Split out of
/// ``TranscriptionViewModel`` so the main file stays within the length limit. The shortcut,
/// activation-mode, recording-presentation, and MCP-server codecs live alongside the rest of the
/// shortcut handling in ``TranscriptionViewModel`` (see `+ShortcutSupport`).
extension TranscriptionViewModel {
    // MARK: - Custom dictionary persistence

    static func loadCustomDictionary() -> [CustomDictionaryEntry] {
        guard let data = UserDefaults.standard.data(forKey: customDictionaryKey) else { return [] }
        return (try? JSONDecoder().decode([CustomDictionaryEntry].self, from: data)) ?? []
    }

    static func saveCustomDictionary(_ entries: [CustomDictionaryEntry]) {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: customDictionaryKey)
        }
    }

    // MARK: - Dictation cleanup prompt

    /// The persisted, user-editable cleanup instruction block, falling back to the built-in default.
    static func loadCleanupPrompt() -> String {
        UserDefaults.standard.string(forKey: cleanupPromptKey) ?? CleanupPrompt.defaultInstructions
    }

    // MARK: - Selected ASR model

    static func loadSelectedModel() -> AsrModel {
        let raw = UserDefaults.standard.string(forKey: selectedModelKey)
        guard let raw else { return .parakeetEouEnglish }
        return AsrModel(rawValue: raw) ?? renamedModels[raw] ?? .parakeetEouEnglish
    }

    /// Raw values of retired cases, mapped to what replaced them. Without this a user who
    /// had picked a renamed model is silently dropped back to the English default. The
    /// Parakeet CTC zh-CN rows went first: FluidAudio deleted that experimental model, and
    /// Mandarin now runs on Paraformer-large (zh) at the matching precision.
    private static let renamedModels: [String: AsrModel] = [
        "parakeetCtcInt8": .paraformerZhInt8,
        "parakeetCtcFp32": .paraformerZhFp16
    ]
}
