import CoreML
import FluidAudio
import Foundation

/// Single source of truth for on-disk model state: which FluidAudio bundles are
/// downloaded, how to download them (with progress), and how to delete them.
/// Centralizing the per-family cache paths and download APIs keeps the Settings
/// model manager and the engines in agreement.
///
/// Qwen is server-based (no download), so it is reported as `.downloaded` and is
/// skipped by `download`/`delete`.
enum ModelStore {
    /// `~/Library/Application Support/FluidAudio/Models` — FluidAudio's cache root.
    static var cacheRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FluidAudio", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    /// `…/FluidAudio/Models/paraformer-large-zh`. FluidAudio derives this from the repo
    /// name but exposes no accessor for it, so it is recomposed from the same pieces.
    static var paraformerDirectory: URL {
        cacheRoot.appendingPathComponent(Repo.paraformerLargeZh.folderName, isDirectory: true)
    }

    // MARK: - Presence

    static func isDownloaded(_ model: AsrModel) -> Bool {
        switch model {
        case .qwenChinese:
            return true // server-based; not a downloadable bundle
        case .parakeetEouEnglish:
            // EOU nests under parakeet-eou-streaming/<repo>/<chunk>ms; search the tree for a
            // directory holding the FULL required set. Any-single-bundle presence classified a
            // partial download (quit/network drop mid-fetch) as complete, leaving Settings
            // offering only Delete while the model couldn't actually load.
            return containsCompleteBundle(
                under: cacheRoot.appendingPathComponent("parakeet-eou-streaming"),
                required: eouRequiredFiles
            )
        case .nemotronMultilingual:
            // "auto" routes to the full-vocab `multilingual` build. Require the full file set,
            // not just metadata.json (FluidAudio exposes no modelsExist for this family).
            let directory = cacheRoot
                .appendingPathComponent("nemotron-multilingual/multilingual")
                .appendingPathComponent("\(NemotronMultilingualEngine.chunkMs)ms")
            return bundleComplete(at: directory, required: nemotronRequiredFiles)
        case .parakeetTdtV3:
            return AsrModels.modelsExist(
                at: AsrModels.defaultCacheDirectory(for: .v3), version: .v3
            )
        case .paraformerZhInt8, .paraformerZhFp16:
            // Both precisions live in one bundle (downloaded together), but each row
            // still checks its own weights so a partial fetch can't report as complete.
            return paraformerBundleComplete(
                at: paraformerDirectory, int8: model.paraformerUseInt8 == true
            )
        }
    }

    /// FluidAudio's own completeness check for a Paraformer bundle, re-exposed so tests can drive
    /// the production path against a temp directory without importing FluidAudio.
    static func paraformerBundleComplete(at directory: URL, int8: Bool) -> Bool {
        ParaformerModels.modelsExist(at: directory, precision: int8 ? .int8 : .fp16)
    }

    /// The files a Paraformer bundle needs for one precision. Mirrors what
    /// `paraformerBundleComplete` requires; a test pins the two against each other, so an upstream
    /// rename shows up here rather than as a model that silently reports as missing.
    static func paraformerRequiredFiles(int8: Bool) -> Set<String> {
        [
            ModelNames.ParaformerZh.preprocessorFile,
            (int8 ? ModelNames.ParaformerZh.encoderInt8 : ModelNames.ParaformerZh.encoder) + ".mlmodelc",
            ModelNames.ParaformerZh.cifAlphasFile,
            (int8 ? ModelNames.ParaformerZh.decoderInt8 : ModelNames.ParaformerZh.decoder) + ".mlmodelc",
            ModelNames.ParaformerZh.vocabularyFile
        ]
    }

    // MARK: - Download

    static func download(
        _ model: AsrModel,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let handler: ProgressHandler = { p in progress(p.fractionCompleted) }

        switch model {
        case .qwenChinese:
            return // nothing to download
        case .parakeetEouEnglish:
            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndNeuralEngine
            let manager = StreamingEouAsrManager(
                configuration: config, chunkSize: .ms160, eouDebounceMs: 1280
            )
            try await manager.loadModels(to: nil, configuration: nil) { p in
                progress(p.fractionCompleted)
            }
        case .nemotronMultilingual:
            _ = try await StreamingNemotronMultilingualAsrManager.downloadVariant(
                languageCode: NemotronMultilingualEngine.downloadLanguage,
                chunkMs: NemotronMultilingualEngine.chunkMs,
                progressHandler: handler
            )
        case .parakeetTdtV3:
            _ = try await AsrModels.download(
                version: .v3, encoderPrecision: .int8, progressHandler: handler
            )
        case .paraformerZhInt8, .paraformerZhFp16:
            // One repo carries both precisions, so either row fetches both.
            _ = try await ParaformerModels.download(
                precision: model.paraformerUseInt8 == true ? .int8 : .fp16, progressHandler: handler
            )
        }
    }

    // MARK: - Delete

    static func delete(_ model: AsrModel) throws {
        let directory: URL?
        switch model {
        case .qwenChinese:
            directory = nil
        case .parakeetEouEnglish:
            directory = cacheRoot.appendingPathComponent("parakeet-eou-streaming")
        case .nemotronMultilingual:
            directory = cacheRoot.appendingPathComponent("nemotron-multilingual")
        case .parakeetTdtV3:
            directory = AsrModels.defaultCacheDirectory(for: .v3)
        case .paraformerZhInt8, .paraformerZhFp16:
            directory = paraformerDirectory
        }

        guard let directory else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: directory.path) {
            try fm.removeItem(at: directory)
        }
    }

    // MARK: - Presence internals (internal, not private, so tests can pin them)

    /// The EOU streaming bundle's required file set (FluidAudio's own download manifest).
    /// Re-exposed here so tests reach it without importing FluidAudio.
    static var eouRequiredFiles: Set<String> { ModelNames.ParakeetEOU.requiredModels }

    /// The Nemotron-multilingual required file set (FluidAudio exposes no `modelsExist` for it).
    static let nemotronRequiredFiles: Set<String> = [
        ModelNames.NemotronMultilingualStreaming.preprocessorFile,
        ModelNames.NemotronMultilingualStreaming.encoderFile,
        ModelNames.NemotronMultilingualStreaming.decoderFile,
        ModelNames.NemotronMultilingualStreaming.jointFile,
        ModelNames.NemotronMultilingualStreaming.tokenizer,
        ModelNames.NemotronMultilingualStreaming.metadata
    ]

    /// Whether some directory under `root` contains every file in `required` — robust to
    /// FluidAudio's nested cache layouts (e.g. parakeet-eou-streaming/<repo>/<chunk>ms).
    static func containsCompleteBundle(under root: URL, required: Set<String>) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return false }
        if bundleComplete(at: root, required: required) { return true }
        guard let enumerator = fm.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return false }
        for case let item as URL in enumerator where item.hasDirectoryPath {
            // A .mlmodelc/.mlpackage is itself a directory tree; never a bundle *container*.
            if item.pathExtension == "mlmodelc" || item.pathExtension == "mlpackage" {
                enumerator.skipDescendants()
                continue
            }
            if bundleComplete(at: item, required: required) { return true }
        }
        return false
    }

    /// Every required name exists directly inside `directory`. A `.mlmodelc` entry also accepts
    /// the uncompiled `.mlpackage` layout, which FluidAudio loads too.
    static func bundleComplete(at directory: URL, required: Set<String>) -> Bool {
        let fm = FileManager.default
        return required.allSatisfy { name in
            if fm.fileExists(atPath: directory.appendingPathComponent(name).path) { return true }
            guard name.hasSuffix(".mlmodelc") else { return false }
            let package = String(name.dropLast(".mlmodelc".count)) + ".mlpackage"
            return fm.fileExists(atPath: directory.appendingPathComponent(package).path)
        }
    }
}
