import DeepAgentsMLX

/// Cross-query prefix KV-cache ownership for on-device models.
///
/// Each resident model gets one ``PrefixCacheSlot``, handed to every `MlxChatModel` built for it
/// (the Ask / HUD / deep-agent paths), so a new query reuses the previous query's system+tools
/// prefix instead of re-prefilling the whole ~10k-token prompt. The slot's KV is tied to the
/// resident container, so `unload(_:)` drops it (see `MlxModelManager`).
extension MlxModelManager {
    /// The per-model prefix cache slot, created on demand. Internal so the deep-agent idle layer can
    /// hand it to the models it builds too.
    func prefixSlot(for id: String) -> PrefixCacheSlot {
        if let slot = prefixSlots[id] { return slot }
        let slot = PrefixCacheSlot()
        prefixSlots[id] = slot
        return slot
    }
}
