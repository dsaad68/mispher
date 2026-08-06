import DeepAgentsMLX
import Foundation
@testable import Mispher
import Testing

/// The Ask defaults are only consulted on a first run, which is exactly when nobody is watching:
/// a default naming a model the catalog doesn't carry leaves the agent unable to load anything,
/// with no setting to point at as the cause.
struct DeepAgentVariantTests {
    @Test func theDefaultPlannerIsAModelTheCatalogActuallyCarries() {
        let planner = MlxModel.catalog.first { $0.id == DeepAgentVariant.defaultPlannerID }
        let model = try? #require(planner)
        #expect(model?.kind == .language, "the planner must be a text model, not a VLM")
    }

    @Test func theDefaultPlannerIsTheSmallOneWeShipAsTheDefault() {
        // Deliberately the 2.6B 8-bit row (~2.9 GB), not the 8B-A1B MoE (~9 GB): a first run has to
        // complete on any Apple Silicon Mac. If this changes, it should be a decision, not a drift.
        #expect(DeepAgentVariant.defaultPlannerID == "LiquidAI/LFM2.5-2.6B-MLX/8bit")
        let planner = MlxModel.catalog.first { $0.id == DeepAgentVariant.defaultPlannerID }
        #expect((planner?.approxGB ?? .greatestFiniteMagnitude) < 4.0)
    }

    @Test func visionDefaultsToNoneAndIsNotTreatedAsACatalogId() {
        // An empty id means "run the planner blind"; anything else here would send the vision
        // subagent looking for a model nobody chose.
        #expect(DeepAgentVariant.defaultVisionID.isEmpty)
        #expect(!MlxModel.catalog.contains { $0.id == DeepAgentVariant.defaultVisionID })
    }

    @Test func theSentinelIsNotACatalogIdAndResolvesToTheEntry() {
        // MlxModelManager branches on this sentinel to build the deep agent; if it ever collided
        // with a real catalog id, that model would become unreachable.
        #expect(!MlxModel.catalog.contains { $0.id == DeepAgentVariant.deepAgentID })
        #expect(DeepAgentVariant.variant(for: DeepAgentVariant.deepAgentID)?.id == DeepAgentVariant.deepAgentID)
        #expect(DeepAgentVariant.variant(for: DeepAgentVariant.defaultPlannerID) == nil)
    }
}
