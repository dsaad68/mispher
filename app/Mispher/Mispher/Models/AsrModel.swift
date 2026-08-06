import DeepAgentsMLX
import Foundation

/// A selectable transcription model. Most are on-device FluidAudio CoreML
/// bundles the user downloads; Qwen is reached over HTTP via a local
/// `llama-server`. The user picks one from the header dropdown (only downloaded
/// models are activatable) and manages downloads in Settings.
enum AsrModel: String, CaseIterable, Identifiable, Sendable {
    /// Parakeet realtime EOU 120M — native ANE streaming, English. (Current default.)
    case parakeetEouEnglish
    /// Nemotron 3.5 Streaming Multilingual 0.6B — native ANE streaming, ~40 languages.
    case nemotronMultilingual
    /// Parakeet TDT v3 — batch, 25 European languages.
    case parakeetTdtV3
    /// Paraformer-large (zh) — batch, Mandarin Chinese, int8 weights (smaller, ANE).
    case paraformerZhInt8
    /// Paraformer-large (zh) — batch, Mandarin Chinese, fp16 weights (ANE).
    case paraformerZhFp16
    /// Qwen3-ASR via local llama-server (HTTP), Chinese.
    case qwenChinese

    var id: String { rawValue }

    /// The model a persisted selection names, mapping retired case names onto what replaced them;
    /// `nil` when the value names nothing we still ship (the caller falls back to the default).
    ///
    /// Renaming a case changes its raw value, so without this a user who had picked the renamed
    /// model is silently dropped back to the English default with no explanation.
    static func persisted(_ raw: String) -> AsrModel? {
        AsrModel(rawValue: raw) ?? renamed[raw]
    }

    /// Retired raw values → their replacements. The Parakeet CTC zh-CN rows went first: FluidAudio
    /// deleted that experimental model, and Mandarin now runs on Paraformer-large (zh) at the
    /// matching precision (its fp16 row standing in for the CTC build's fp32).
    static let renamed: [String: AsrModel] = [
        "parakeetCtcInt8": .paraformerZhInt8,
        "parakeetCtcFp32": .paraformerZhFp16
    ]

    /// For the two Paraformer rows, which weight precision this case runs (nil otherwise).
    /// Kept as a `Bool?` rather than FluidAudio's `ParaformerPrecision` so the model layer
    /// stays free of the ASR dependency.
    var paraformerUseInt8: Bool? {
        switch self {
        case .paraformerZhInt8: return true
        case .paraformerZhFp16: return false
        default: return nil
        }
    }

    /// Rows that share one on-disk download. The Paraformer int8/fp16 variants come from a
    /// single FluidAudio repo (both precisions), so downloading or deleting one affects both.
    var downloadSiblings: [AsrModel] {
        switch self {
        case .paraformerZhInt8, .paraformerZhFp16: return [.paraformerZhInt8, .paraformerZhFp16]
        default: return [self]
        }
    }

    /// Full name shown in the dropdown and Settings rows.
    var displayName: String {
        switch self {
        case .parakeetEouEnglish: return "Parakeet EOU"
        case .nemotronMultilingual: return "Nemotron Multilingual"
        case .parakeetTdtV3: return "Parakeet TDT v3"
        case .paraformerZhInt8: return "Paraformer 中文 · int8"
        case .paraformerZhFp16: return "Paraformer 中文 · fp16"
        case .qwenChinese: return "Qwen3-ASR"
        }
    }

    /// Compact name shown on the header pill.
    var shortName: String {
        switch self {
        case .parakeetEouEnglish: return "Parakeet EOU"
        case .nemotronMultilingual: return "Nemotron"
        case .parakeetTdtV3: return "Parakeet v3"
        case .paraformerZhInt8: return "Paraformer int8"
        case .paraformerZhFp16: return "Paraformer fp16"
        case .qwenChinese: return "Qwen"
        }
    }

    /// One-line descriptor for the Settings rows.
    var subtitle: String {
        switch self {
        case .parakeetEouEnglish: return "Streaming · English · ~0.5 GB"
        case .nemotronMultilingual: return "Streaming · 40 languages · ~1.1 GB"
        case .parakeetTdtV3: return "Batch · 25 European langs · ~1.1 GB"
        case .paraformerZhInt8: return "Batch · Mandarin 中文 · int8 · ~0.2 GB"
        case .paraformerZhFp16: return "Batch · Mandarin 中文 · fp16 · ~0.4 GB"
        case .qwenChinese: return "Server · Chinese · llama-server"
        }
    }

    /// True streaming (token-by-token) vs. batch re-transcription.
    var isStreaming: Bool {
        switch self {
        case .parakeetEouEnglish, .nemotronMultilingual: return true
        case .parakeetTdtV3, .paraformerZhInt8, .paraformerZhFp16, .qwenChinese: return false
        }
    }

    /// Qwen needs a running local `llama-server` rather than a downloadable bundle.
    var requiresLocalServer: Bool { self == .qwenChinese }

    /// Whether this is a downloadable FluidAudio model bundle (everything but Qwen).
    var isDownloadable: Bool { !requiresLocalServer }

    /// Status line shown once the engine is prepared and ready to record.
    var readyMessage: String {
        switch self {
        case .qwenChinese:
            return "Ready — Qwen server reachable. Press Space to talk."
        default:
            return "Ready — \(displayName). Press Space to talk."
        }
    }
}
