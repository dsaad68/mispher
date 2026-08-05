import DeepAgents
import Foundation
@testable import Mispher
import Testing

/// Cancelling or deleting a chat must unwedge a run suspended on a tool approval: the
/// continuation in `requestToolApproval` isn't cancellation-aware, so `cancelChat` resolves it
/// with a rejection. Without that, the thread stays "generating" forever and `sendDeepAgent`'s
/// guard blocks every new message on it.
struct ChatLifecycleTests {
    private func pendingApproval(on manager: MlxModelManager, scope: String) async -> Task<ToolApprovalDecision, Never> {
        let request = ToolApprovalRequest(
            id: UUID(), toolName: "read_file", arguments: [:],
            description: "read", allowedDecisions: [.approve, .reject]
        )
        let run = Task { await manager.requestToolApproval(request, scope: scope) }
        while await manager.pendingToolApproval(for: scope) == nil { await Task.yield() }
        return run
    }

    @MainActor @Test func cancelChatRejectsPendingApproval() async {
        let manager = MlxModelManager()
        let run = await pendingApproval(on: manager, scope: "thread-A")

        manager.cancelChat("thread-A")

        let decision = await run.value
        #expect(decision.type == .reject)
        #expect(manager.pendingToolApproval(for: "thread-A") == nil)
    }

    @MainActor @Test func cancelChatLeavesOtherScopesPending() async {
        let manager = MlxModelManager()
        let runA = await pendingApproval(on: manager, scope: "thread-A")
        let runB = await pendingApproval(on: manager, scope: "thread-B")

        manager.cancelChat("thread-A")

        #expect(manager.pendingToolApproval(for: "thread-B") != nil)
        _ = await runA.value
        manager.resolveToolApproval(.approve, scope: "thread-B")
        let decisionB = await runB.value
        #expect(decisionB.type == .approve)
    }

    @MainActor @Test func deleteConversationRejectsPendingApproval() async {
        let manager = MlxModelManager()
        let run = await pendingApproval(on: manager, scope: "thread-A")

        manager.deleteConversation("thread-A")

        let decision = await run.value
        #expect(decision.type == .reject)
        #expect(manager.pendingToolApproval(for: "thread-A") == nil)
        #expect(manager.activeConversationId != "thread-A")
    }
}
