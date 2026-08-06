import Foundation
@testable import Mispher
import Testing

/// `AsrModel`'s raw values are persisted in `UserDefaults`, so they are a storage format, not just
/// case names: renaming one silently invalidates the selection of every user who had picked it.
/// These pin the migration and the facts the Settings rows and engine factory read off each case.
struct AsrModelTests {
    // MARK: - Persisted selection

    @Test func retiredChineseRowsResolveToTheirParaformerReplacement() {
        // FluidAudio deleted the experimental Parakeet CTC zh-CN model, so both rows were renamed.
        // Anyone who had selected one must land on Paraformer at the matching precision rather
        // than being dropped back to the English default.
        #expect(AsrModel.persisted("parakeetCtcInt8") == .paraformerZhInt8)
        #expect(AsrModel.persisted("parakeetCtcFp32") == .paraformerZhFp16)
    }

    @Test func everyRetiredNameMapsToACaseWeStillShip() {
        // A mapping that points at a case which is itself later renamed would resolve to nothing.
        for (retired, replacement) in AsrModel.renamed {
            #expect(AsrModel.allCases.contains(replacement), "\(retired) maps outside the enum")
            #expect(AsrModel(rawValue: retired) == nil, "\(retired) is not retired - it still exists")
        }
    }

    @Test func currentSelectionsRoundTripAndUnknownOnesDoNot() {
        for model in AsrModel.allCases {
            #expect(AsrModel.persisted(model.rawValue) == model)
        }
        // nil, not a default: the caller decides the fallback, and a typo must not silently
        // resolve to some arbitrary model.
        #expect(AsrModel.persisted("someModelWeNeverShipped") == nil)
        #expect(AsrModel.persisted("") == nil)
    }

    // MARK: - The Paraformer rows

    @Test func paraformerRowsCarryTheirPrecisionAndNothingElseDoes() {
        #expect(AsrModel.paraformerZhInt8.paraformerUseInt8 == true)
        #expect(AsrModel.paraformerZhFp16.paraformerUseInt8 == false)
        for model in AsrModel.allCases where model != .paraformerZhInt8 && model != .paraformerZhFp16 {
            #expect(model.paraformerUseInt8 == nil, "\(model.rawValue) claims a Paraformer precision")
        }
    }

    @Test func theTwoParaformerRowsShareOneDownload() {
        // One FluidAudio repo carries both precisions, so downloading or deleting either row has
        // to move both - otherwise Settings offers Download for a model already on disk.
        let expected: Set<AsrModel> = [.paraformerZhInt8, .paraformerZhFp16]
        #expect(Set(AsrModel.paraformerZhInt8.downloadSiblings) == expected)
        #expect(Set(AsrModel.paraformerZhFp16.downloadSiblings) == expected)
    }

    @Test func everyOtherRowIsItsOwnOnlySibling() {
        for model in AsrModel.allCases where model.paraformerUseInt8 == nil {
            #expect(model.downloadSiblings == [model], "\(model.rawValue) shares a download")
        }
    }

    @Test func paraformerIsABatchModelNotAStreamingOne() {
        // It is wrapped by BatchReprocessEngine; claiming streaming would route it down the
        // live-partials path it cannot serve.
        #expect(!AsrModel.paraformerZhInt8.isStreaming)
        #expect(!AsrModel.paraformerZhFp16.isStreaming)
    }

    // MARK: - Row presentation

    @Test func everyRowIsLabelledAndDownloadableExceptTheServerBackedOne() {
        for model in AsrModel.allCases {
            #expect(!model.displayName.isEmpty)
            #expect(!model.shortName.isEmpty)
            #expect(!model.subtitle.isEmpty)
            #expect(model.isDownloadable == !model.requiresLocalServer)
        }
        #expect(AsrModel.qwenChinese.requiresLocalServer)
    }

    @Test func theParaformerRowsAdvertiseTheirOwnPrecision() {
        // The two rows differ only by precision, so a copy-paste that leaves both saying the same
        // thing makes them indistinguishable in Settings.
        #expect(AsrModel.paraformerZhInt8.displayName != AsrModel.paraformerZhFp16.displayName)
        #expect(AsrModel.paraformerZhInt8.subtitle.contains("int8"))
        #expect(AsrModel.paraformerZhFp16.subtitle.contains("fp16"))
    }
}
