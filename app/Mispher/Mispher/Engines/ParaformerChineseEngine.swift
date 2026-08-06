import FluidAudio

/// Batch backend for Paraformer-large (zh) Mandarin via FluidAudio's
/// `ParaformerManager`. Wrapped by `BatchReprocessEngine` to produce live partials.
/// The model ships fp16 and int8 encoder/decoder weights in one download; `useInt8`
/// chooses which pair the manager loads - both run on the ANE, and FluidAudio
/// reports int8 as accuracy-neutral (unchanged AISHELL CER) at about half the size.
///
/// Replaces the Parakeet CTC zh-CN backend, whose model FluidAudio removed in 0.15.x
/// for being experimental.
actor ParaformerZhBackend: BatchTranscriber {
    private let useInt8: Bool
    private var manager: ParaformerManager?

    init(useInt8: Bool) {
        self.useInt8 = useInt8
    }

    private var precision: ParaformerPrecision { useInt8 ? .int8 : .fp16 }

    func prepare(status: @escaping @Sendable (String) -> Void) async throws {
        if manager != nil { return }

        status("Loading Paraformer 中文…")
        // NB: the decoder's cross-attention memory is fixed at 512 post-LFR frames, so
        // FluidAudio truncates longer audio - turns stay well inside that.
        let manager = try await ParaformerManager.load(precision: precision) { progress in
            status("Downloading model… \(Int(progress.fractionCompleted * 100))%")
        }
        self.manager = manager
        status("Model ready (ANE)")
    }

    func transcribe(samples: [Float], sourceRate: Double) async throws -> String {
        guard let manager else { return "" }
        // ParaformerManager expects 16 kHz mono samples.
        let samples16k = Resampler.to16kMono(samples, sourceRate: sourceRate)
        // Unlike the CTC decoder this replaces, Paraformer joins its character tokens
        // with no separator and only emits a space for a SentencePiece word boundary,
        // so the output needs no CJK space collapsing.
        return try await manager.transcribe(audio: samples16k)
    }
}
