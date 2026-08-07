import DeepAgents
import Foundation

/// One entry in the agent's execution timeline, recorded in the order it happened: a
/// round's reasoning, a (non-todo) tool call, or a snapshot of the to-do plan. Rendering
/// these in sequence shows the model's actual flow — reason → tool → plan → reason → answer
/// — instead of grouping everything by type.
///
/// Lives in MispherCore (not the SwiftUI layer) because `MlxModelManager` records a timeline
/// on each chat message; the app's `AgentTimelineView` renders these.
public struct AgentStep: Identifiable, Sendable {
    public let id: UUID
    public var kind: Kind
    /// The concurrent batch this tool call ran in, shared with its siblings; nil when it ran on
    /// its own. Steps of one batch really did run at the same time, and the timeline says so.
    public var batchID: UUID?

    public init(id: UUID = UUID(), kind: Kind, batchID: UUID? = nil) {
        self.id = id
        self.kind = kind
        self.batchID = batchID
    }

    public enum Kind: Sendable {
        /// A `<think>` reasoning block for one model round.
        case reasoning(String)
        /// A tool call and its result. `write_todos` is not represented here — it shows as a
        /// `.todos` checklist instead. `imageURL` is an optional image the tool produced (e.g. a
        /// screenshot), rendered as a thumbnail. `subagent` names the subagent a `task` delegated
        /// to; `output` accumulates streamed progress while running and holds the final result once
        /// `done`.
        case tool(
            name: String, input: String, output: String?, imageURL: URL? = nil,
            subagent: String? = nil, done: Bool = false
        )
        /// The to-do plan at the point a `write_todos` call updated it.
        case todos([TodoItem])
    }
}

/// Folds the agent's `AgentEvent` stream into an ordered `[AgentStep]` timeline plus the
/// still-streaming text of the current round and the final answer. Pure (no UI / actor
/// state) so it can be unit-tested and reused by both the main Ask view and the chat.
public struct AgentTimelineBuilder {
    /// Completed steps, in execution order.
    public private(set) var steps: [AgentStep] = []
    /// The current round's visible answer text as it streams.
    public private(set) var streamingText = ""
    /// The current round's chain-of-thought as it streams on the reasoning channel.
    public private(set) var streamingReasoning = ""
    /// The final answer (set once the last, tool-free round completes).
    public private(set) var answer = ""

    public init() {}

    private static let todosToolName = "write_todos"

    public mutating func consume(_ event: AgentEvent) {
        switch event {
        case .token(let chunk, _):
            streamingText += chunk

        case .reasoningToken(let chunk):
            streamingReasoning += chunk

        case .roundCompleted(let hadToolCalls):
            // Reasoning streams on its own channel now; also split any inline `<think>` still left in
            // the answer text (a model that inlines it) and merge the two.
            let parsed = ThinkingSplit.split(streamingText)
            var reasoningParts = [streamingReasoning, parsed.thinking ?? ""].filter { !$0.isEmpty }
            streamingText = ""
            streamingReasoning = ""
            if hadToolCalls {
                // A tool round's visible text is pre-tool reasoning; show it if nothing else streamed.
                if reasoningParts.isEmpty, !parsed.answer.isEmpty { reasoningParts.append(parsed.answer) }
                appendReasoning(reasoningParts.isEmpty ? nil : reasoningParts.joined(separator: "\n\n"))
            } else {
                appendReasoning(reasoningParts.isEmpty ? nil : reasoningParts.joined(separator: "\n\n"))
                answer = parsed.answer
            }

        case .toolStarted(let name, let input, let callID, let batchID):
            guard name != Self.todosToolName else { break }
            // The step is keyed by the tool call, so the round's later events reach this exact card
            // even when several tools are running at once (see the pairing note on `AgentEvent`).
            steps.append(AgentStep(
                id: callID ?? UUID(),
                kind: .tool(name: name, input: input, output: nil),
                batchID: batchID
            ))

        case .toolProgress(let name, let subagent, let delta, let callID):
            appendToolProgress(name: name, subagent: subagent, delta: delta, callID: callID)

        case .toolCompleted(let name, let result, let imageURL, _, let callID):
            setToolOutput(name: name, output: result, imageURL: imageURL, callID: callID)

        case .toolFailed(let name, let error, let callID):
            setToolOutput(name: name, output: "⚠️ \(error)", callID: callID)

        case .todosUpdated(let todos):
            steps.append(AgentStep(kind: .todos(todos)))

        case .contextCompacted:
            break // the compaction note is surfaced by the chat view-model, not the timeline

        case .completed, .failed:
            break
        }
    }

    private mutating func appendReasoning(_ text: String?) {
        guard let text, !text.isEmpty else { return }
        steps.append(AgentStep(kind: .reasoning(text)))
    }

    private mutating func setToolOutput(
        name: String, output: String, imageURL: URL? = nil, callID: UUID? = nil
    ) {
        guard name != Self.todosToolName else { return }
        guard
            let index = openToolStep(name: name, callID: callID),
            case .tool(let n, let input, _, let existingImage, let subagent, _) = steps[index].kind
        else { return }
        steps[index].kind = .tool(
            name: n, input: input, output: output,
            imageURL: imageURL ?? existingImage, subagent: subagent, done: true
        )
    }

    /// The still-running step an event belongs to: the one keyed by its `callID`, since a round's
    /// tools may run at once and "the most recent card with this name" would be a coin flip between
    /// three open `read_file`s. Without an id, fall back to that older rule.
    private func openToolStep(name: String, callID: UUID?) -> Int? {
        if let callID {
            return steps.firstIndex {
                guard case .tool(_, _, _, _, _, let done) = $0.kind else { return false }
                return $0.id == callID && !done
            }
        }
        return steps.lastIndex {
            if case .tool(let n, _, _, _, _, let done) = $0.kind { return n == name && !done }
            return false
        }
    }

    /// Accumulate a still-running tool's streamed output and attach its subagent label; an empty
    /// `delta` only sets the label.
    private mutating func appendToolProgress(
        name: String, subagent: String?, delta: String, callID: UUID? = nil
    ) {
        guard name != Self.todosToolName else { return }
        guard
            let index = openToolStep(name: name, callID: callID),
            case .tool(let n, let input, let output, let image, let existingSub, _) = steps[index].kind
        else { return }
        steps[index].kind = .tool(
            name: n, input: input,
            output: delta.isEmpty ? output : (output ?? "") + delta,
            imageURL: image, subagent: subagent ?? existingSub, done: false
        )
    }
}
