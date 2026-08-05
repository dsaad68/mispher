import DeepAgents
import DeepAgentsMLX
import Foundation

/// One-shot text transforms - translate, dictation cleanup, voice rewrite - split out of
/// ``MlxModelManager`` to keep that file in budget. Each loads its instruct model on demand under
/// a run-scoped owner, drives a single no-tool agent round, and returns the final answer (nil on
/// failure so callers can fall back to the untransformed text).
extension MlxModelManager {
    // MARK: - Translation

    /// Translate `text` into `targetLanguage` using the (loaded-on-demand) instruct model
    /// `modelId`. `prompt` is the user-editable instruction block (Settings ▸ Translate); the
    /// target language is substituted into it. Returns nil on failure. Used by the Translate pass.
    public func translate(_ text: String, prompt: String, modelId: String, targetLanguage: String) async -> String? {
        // Run-scoped claim so the model loads on demand and frees afterwards unless the warmed
        // translation toggle (the `.translation` owner) is also keeping it resident.
        retain(modelId, by: .translationRun)
        defer { release(modelId, by: .translationRun) }
        await loadTasks[modelId]?.value
        guard let container = containers[modelId],
              let model = MlxModel.catalog.first(where: { $0.id == modelId })
        else { return nil }

        // Translation is a pure transform: drive it through a no-tool ReAct agent (single
        // model round) and read the final answer off the event stream. `supportsVision` is
        // false — the Translate pass always runs on a text instruct model.
        let chatModel = MlxChatModel(
            container: container, supportsVision: false, modelID: model.id,
            generateParameters: model.agentParameters, codecFamily: model.codecFamily, startsInReasoning: model.startsInReasoning
        )
        let agent = TranslationAgent.make(
            model: chatModel, instructions: prompt, targetLanguage: targetLanguage, text: text,
            messageLog: AgentLogSettings.makeLog()
        )

        let (events, continuation) = AsyncStream<AgentEvent>.makeStream()
        let runTask = Task.detached {
            let ok = await agent.run([.human(text)]) { continuation.yield($0) }
            continuation.finish()
            return ok
        }
        var builder = AgentTimelineBuilder()
        for await event in events { builder.consume(event) }
        let ok = await runTask.value
        let answer = builder.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return ok && !answer.isEmpty ? answer : nil
    }

    // MARK: - Dictation cleanup

    /// Clean up a raw transcript with the (loaded-on-demand) instruct model `modelId`:
    /// punctuation, capitalization, filler/number/abbreviation fixes, dictation commands.
    /// Returns nil on failure (e.g. the model isn't downloaded) so the caller can fall back
    /// to the un-cleaned text. Mirrors ``translate(_:modelId:targetLanguage:)``. `prompt` is the
    /// user-editable instruction block (Settings ▸ Dictation); the transcript is baked into it.
    public func cleanup(_ text: String, prompt: String, modelId: String) async -> String? {
        // Distinct in-flight owner so disabling AI cleanup mid-run (which releases the warmed
        // `.cleanup` owner) can't unload the model before this run finishes.
        retain(modelId, by: .cleanupRun)
        defer { release(modelId, by: .cleanupRun) }
        await loadTasks[modelId]?.value
        guard let container = containers[modelId],
              let model = MlxModel.catalog.first(where: { $0.id == modelId })
        else { return nil }

        // Cleanup is a pure text transform: drive it through a no-tool ReAct agent (single
        // model round) and read the final answer off the event stream. Always a text model.
        let chatModel = MlxChatModel(
            container: container, supportsVision: false, modelID: model.id,
            generateParameters: model.agentParameters, codecFamily: model.codecFamily, startsInReasoning: model.startsInReasoning
        )
        let agent = CleanupAgent.make(
            model: chatModel, instructions: prompt, text: text, messageLog: AgentLogSettings.makeLog()
        )

        // The transcript lives in the system prompt; drive the run with a fixed neutral user turn so
        // a dictated question is cleaned, not answered.
        let (events, continuation) = AsyncStream<AgentEvent>.makeStream()
        let runTask = Task.detached {
            let ok = await agent.run([.human(CleanupPrompt.userDirective)]) { continuation.yield($0) }
            continuation.finish()
            return ok
        }
        var builder = AgentTimelineBuilder()
        for await event in events { builder.consume(event) }
        let ok = await runTask.value
        let answer = builder.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return ok && !answer.isEmpty ? answer : nil
    }

    // MARK: - Rewrite (edit selected text by voice)

    /// Apply a spoken `instruction` to `selection` with the (loaded-on-demand) instruct model
    /// `modelId`, returning the rewritten text (nil on failure, e.g. the model isn't
    /// downloaded). Mirrors ``cleanup(_:modelId:)`` — the selection is baked into the system
    /// prompt and the instruction is the human turn. `prompt` is the user-editable instruction
    /// block (Settings ▸ Rewrite); the selected text is appended to it automatically.
    public func rewrite(selection: String, instruction: String, prompt: String, modelId: String) async -> String? {
        // Loaded on demand and freed afterwards — reference-counted, so it stays resident only
        // if another feature (cleanup/translation/ask) also uses the same model.
        retain(modelId, by: .rewrite)
        defer { release(modelId, by: .rewrite) }
        await loadTasks[modelId]?.value
        guard let container = containers[modelId],
              let model = MlxModel.catalog.first(where: { $0.id == modelId })
        else { return nil }

        let chatModel = MlxChatModel(
            container: container, supportsVision: false, modelID: model.id,
            generateParameters: model.agentParameters, codecFamily: model.codecFamily, startsInReasoning: model.startsInReasoning
        )
        let agent = RewriteAgent.make(
            model: chatModel, selection: selection, instructions: prompt, messageLog: AgentLogSettings.makeLog()
        )

        let (events, continuation) = AsyncStream<AgentEvent>.makeStream()
        let runTask = Task.detached {
            let ok = await agent.run([.human(instruction)]) { continuation.yield($0) }
            continuation.finish()
            return ok
        }
        var builder = AgentTimelineBuilder()
        for await event in events { builder.consume(event) }
        let ok = await runTask.value
        let answer = builder.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return ok && !answer.isEmpty ? answer : nil
    }

    /// Whether the translation model is loaded and ready.
    func isReady(modelId: String) -> Bool {
        if case .ready = states[modelId] ?? .idle { return true }
        return false
    }
}
