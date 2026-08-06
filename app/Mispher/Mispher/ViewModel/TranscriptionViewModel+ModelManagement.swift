import Foundation

/// ASR model lifecycle - engine selection, downloads, and deletion - split out of
/// ``TranscriptionViewModel`` so the main file stays within the length limit.
@MainActor
extension TranscriptionViewModel {
    // MARK: - Model selection

    /// Re-check on-disk status for every model. Cheap file-existence checks.
    func refreshDownloadStates() async {
        for model in AsrModel.allCases {
            if model.requiresLocalServer {
                downloadStates[model] = .downloaded // server-based; always available
            } else if downloadStates[model]?.isDownloading == true {
                continue // don't clobber an in-flight download
            } else {
                downloadStates[model] = ModelStore.isDownloaded(model) ? .downloaded : .notDownloaded
            }
        }
    }

    /// Prepare the selected model if available; otherwise guide the user to Settings.
    func activateSelectedIfPossible() async {
        if canActivate(selectedModel) {
            await selectEngine(selectedModel)
        } else {
            engine = nil
            state = .idle
            statusMessage = "No model downloaded - open Settings to download one."
        }
    }

    /// Switch the active model from the dropdown. Only downloaded/available
    /// models can be activated (the UI greys out the rest).
    func selectModel(_ model: AsrModel) {
        // `.preparing` is fine (the selection generation supersedes a slow prepare), but a
        // `.finalizing` stop() still needs the current engine — don't swap under it.
        guard model != selectedModel, !isSessionActive, state != .finalizing else { return }
        guard canActivate(model) else {
            statusMessage = "\(model.displayName) isn't downloaded yet - get it in Settings."
            return
        }
        selectedModel = model
        Task { await selectEngine(model) }
    }

    func selectEngine(_ model: AsrModel) async {
        guard !isSessionActive, state != .finalizing else { return }
        engineSelectionGeneration &+= 1
        let generation = engineSelectionGeneration
        state = .preparing
        statusMessage = "Preparing \(model.displayName)…"

        // Server-backed models need their `llama-server` up; start it on demand.
        if model.requiresLocalServer {
            do {
                try await LlamaServerManager.shared.ensureReachable(qwenServerSpec) { [weak self] message in
                    Task { @MainActor in self?.statusMessage = message }
                }
            } catch {
                guard generation == engineSelectionGeneration else { return }
                engine = nil
                let message = Self.describe(error)
                state = .error(message)
                statusMessage = message
                return
            }
            guard generation == engineSelectionGeneration else { return }
        }

        let newEngine = makeEngine(for: model)
        let status: @Sendable (String) -> Void = { [weak self] message in
            Task { @MainActor in
                guard let self, generation == self.engineSelectionGeneration else { return }
                self.statusMessage = message
            }
        }

        do {
            try await newEngine.prepare(status: status)
            guard generation == engineSelectionGeneration else { return }
            engine = newEngine
            state = .idle
            statusMessage = model.readyMessage
        } catch {
            guard generation == engineSelectionGeneration else { return }
            engine = nil
            // A prepare failure with the files no longer (fully) on disk means the "downloaded"
            // state was a partial fetch - demote so Settings offers Download again, not just Delete.
            if !model.requiresLocalServer, !ModelStore.isDownloaded(model) {
                downloadStates[model] = .notDownloaded
            }
            let message = Self.describe(error)
            state = .error(message)
            statusMessage = message
        }
    }

    private func makeEngine(for model: AsrModel) -> any TranscriptionEngine {
        switch model {
        case .parakeetEouEnglish: return ParakeetEngine()
        case .nemotronMultilingual: return NemotronMultilingualEngine(language: nemotronLanguage)
        case .parakeetTdtV3: return BatchReprocessEngine(backend: ParakeetTdtBackend())
        case .paraformerZhInt8: return BatchReprocessEngine(backend: ParaformerZhBackend(useInt8: true))
        case .paraformerZhFp16: return BatchReprocessEngine(backend: ParaformerZhBackend(useInt8: false))
        case .qwenChinese: return QwenEngine(baseURL: qwenServerURL)
        }
    }

    /// How to launch the Qwen3-ASR server if it isn't already running.
    private var qwenServerSpec: LlamaServerManager.Spec {
        LlamaServerManager.Spec(
            role: "Qwen3-ASR server",
            baseURL: qwenServerURL,
            arguments: [
                "-hf", "ggml-org/Qwen3-ASR-1.7B-GGUF",
                "-b", "1024", "-ub", "1024",
                "--host", "127.0.0.1", "--port", "\(qwenServerURL.port ?? 8123)"
            ]
        )
    }

    // MARK: - Model downloads

    func downloadModel(_ model: AsrModel) {
        guard model.isDownloadable, downloadStates[model]?.isDownloading != true else { return }
        // CTC int8/fp32 share one bundle — move every sibling row together.
        let siblings = model.downloadSiblings
        for sibling in siblings { downloadStates[sibling] = .downloading(0) }

        Task {
            let onProgress: @Sendable (Double) -> Void = { [weak self] fraction in
                Task { @MainActor in
                    guard let self else { return }
                    for sibling in siblings where self.downloadStates[sibling]?.isDownloading == true {
                        self.downloadStates[sibling] = .downloading(fraction)
                    }
                }
            }
            do {
                try await ModelStore.download(model, progress: onProgress)
                for sibling in siblings { downloadStates[sibling] = .downloaded }
                // First model on a fresh launch: activate it so the app is usable.
                if engine == nil, !isSessionActive {
                    selectedModel = model
                    await selectEngine(model)
                }
            } catch {
                let message = Self.describe(error)
                for sibling in siblings { downloadStates[sibling] = .failed(message) }
            }
        }
    }

    /// Change the Nemotron language hint; re-prepares it if it's the active model.
    func setNemotronLanguage(_ code: String) {
        guard code != nemotronLanguage else { return }
        nemotronLanguage = code
        if selectedModel == .nemotronMultilingual, !isSessionActive,
           canActivate(.nemotronMultilingual) {
            Task { await selectEngine(.nemotronMultilingual) }
        }
    }

    func deleteModel(_ model: AsrModel) {
        // `!isBusy` keeps a delete from nil-ing `engine` under an in-flight stop()/prepare.
        guard model.isDownloadable, !isSessionActive, !isBusy else { return }
        do {
            try ModelStore.delete(model)
            // Deleting the shared bundle clears every sibling row (CTC int8/fp32).
            let siblings = model.downloadSiblings
            for sibling in siblings { downloadStates[sibling] = .notDownloaded }
            if siblings.contains(selectedModel) {
                engine = nil
                state = .idle
                statusMessage = "Model deleted - download or pick another model."
            }
        } catch {
            statusMessage = "Couldn't delete \(model.displayName): \(Self.describe(error))"
        }
    }
}
