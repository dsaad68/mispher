import Foundation
@testable import Mispher
import Testing

/// `ModelStore`'s presence checks must require a bundle's FULL file set: presence of any single
/// compiled model used to classify a partial download (quit or network drop mid-fetch) as
/// complete, leaving Settings claiming "downloaded" for a model that couldn't load.
struct ModelStoreTests {
    private func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("modelstore-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Create empty placeholder entries (the checks only test existence, not content).
    private func touch(_ names: [String], in dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in names {
            if name.hasSuffix(".mlmodelc") || name.hasSuffix(".mlpackage") {
                try? FileManager.default.createDirectory(
                    at: dir.appendingPathComponent(name), withIntermediateDirectories: true
                )
            } else {
                FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data())
            }
        }
    }

    @Test func completeNestedEouLayoutIsFound() {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        // The real cache nests parakeet-eou-streaming/<repo>/<chunk>ms/<files>.
        let leaf = root.appendingPathComponent("repo/160ms")
        touch(Array(ModelStore.eouRequiredFiles), in: leaf)
        #expect(ModelStore.containsCompleteBundle(under: root, required: ModelStore.eouRequiredFiles))
    }

    @Test func partialDownloadIsNotComplete() {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        // First model landed, then the download was interrupted - the old any-single-.mlmodelc
        // heuristic reported this as downloaded.
        var partial = ModelStore.eouRequiredFiles
        partial.removeFirst()
        touch(Array(partial), in: root.appendingPathComponent("repo/160ms"))
        #expect(!ModelStore.containsCompleteBundle(under: root, required: ModelStore.eouRequiredFiles))
    }

    @Test func missingRootIsNotComplete() {
        let root = tempDir().appendingPathComponent("never-created")
        #expect(!ModelStore.containsCompleteBundle(under: root, required: ["a.mlmodelc"]))
    }

    @Test func metadataAloneIsNotACompleteNemotronBundle() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        touch(["metadata.json"], in: dir)
        #expect(!ModelStore.bundleComplete(at: dir, required: ModelStore.nemotronRequiredFiles))
    }

    @Test func fullNemotronBundleIsComplete() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        touch(Array(ModelStore.nemotronRequiredFiles), in: dir)
        #expect(ModelStore.bundleComplete(at: dir, required: ModelStore.nemotronRequiredFiles))
    }

    // MARK: - Paraformer (Mandarin)

    @Test func aCompleteParaformerBundleIsFoundForEachPrecision() {
        // Pins our file-name understanding against FluidAudio's own check: if upstream renames a
        // stage, this fails here rather than as a downloaded model reporting itself missing.
        for int8 in [true, false] {
            let dir = tempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            touch(Array(ModelStore.paraformerRequiredFiles(int8: int8)), in: dir)
            #expect(ModelStore.paraformerBundleComplete(at: dir, int8: int8))
        }
    }

    @Test func aPartialParaformerBundleIsNotComplete() {
        for int8 in [true, false] {
            let required = Array(ModelStore.paraformerRequiredFiles(int8: int8))
            // Drop one file at a time: every entry has to be load-bearing, or the set is wrong.
            for omitted in required {
                let dir = tempDir()
                defer { try? FileManager.default.removeItem(at: dir) }
                touch(required.filter { $0 != omitted }, in: dir)
                #expect(
                    !ModelStore.paraformerBundleComplete(at: dir, int8: int8),
                    "missing \(omitted) still counted as a complete int8=\(int8) bundle"
                )
            }
        }
    }

    @Test func onePrecisionOnDiskDoesNotMakeTheOtherLookPresent() {
        // The two Settings rows share a download but not their weights; a half-fetched repo must
        // not offer Delete for the precision it never got.
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        touch(Array(ModelStore.paraformerRequiredFiles(int8: true)), in: dir)
        #expect(ModelStore.paraformerBundleComplete(at: dir, int8: true))
        #expect(!ModelStore.paraformerBundleComplete(at: dir, int8: false))
    }

    @Test func paraformerLivesUnderTheFluidAudioCacheRoot() {
        // Delete targets this directory, so a wrong path silently no-ops (Settings keeps offering
        // Delete) or, worse, points somewhere else under Application Support.
        #expect(ModelStore.paraformerDirectory.deletingLastPathComponent() == ModelStore.cacheRoot)
        #expect(ModelStore.paraformerDirectory.lastPathComponent.contains("paraformer"))
    }

    @Test func mlpackageVariantSatisfiesAnMlmodelcRequirement() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // FluidAudio loads either layout; an uncompiled .mlpackage must count for its .mlmodelc name.
        touch(["encoder.mlpackage", "vocab.json"], in: dir)
        #expect(ModelStore.bundleComplete(at: dir, required: ["encoder.mlmodelc", "vocab.json"]))
    }
}
