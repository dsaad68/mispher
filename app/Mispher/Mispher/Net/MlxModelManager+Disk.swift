import DeepAgentsMLX

/// On-disk model file management - the Download / Delete surface behind Settings ▸ Local models.
/// Progress reporting is shared with `load(_:)` via `startDownloadPoll` (in the main file), so a
/// download shows the same live fraction whether the user pressed Download or an on-demand load
/// (picking a planner, a first chat turn) is streaming the model into the HF cache.
extension MlxModelManager {
    public func diskState(for model: MlxModel) -> DiskState { diskStates[model.id] ?? .unknown }

    /// Refresh on-disk presence for every catalog model. Call when the Local-models settings
    /// appear — cheap (a filesystem stat per model). Leaves in-flight downloads alone.
    public func refreshDiskStates() {
        for model in MlxModel.catalog {
            if diskStates[model.id]?.isDownloading == true { continue }
            diskStates[model.id] = MlxModelLoader.isDownloadedOnDisk(model.id) ? .downloaded : .notDownloaded
        }
    }

    /// Download a model's files to the HF cache without loading it into memory. It then loads
    /// fast (no re-download) the first time it's chatted with.
    public func downloadToDisk(_ model: MlxModel) {
        let id = model.id
        guard downloadTasks[id] == nil, diskStates[id]?.isDownloading != true else { return }
        diskStates[id] = .downloading(nil)
        let pollTask = startDownloadPoll(id: id, approxGB: model.approxGB, alsoUpdatesLoadState: false)
        downloadTasks[id] = Task { [weak self] in
            defer { pollTask.cancel() }
            // Mirror load(): a cancelled task (deleteFromDisk during download) must not touch
            // shared state - a delete-then-redownload otherwise had the old task flip the fresh
            // download to `.failed("cancelled")` and drop its task handle, allowing a third
            // concurrent duplicate download.
            do {
                try await MlxModelLoader.downloadSnapshot(id: id) { _ in }
                guard !Task.isCancelled else { return }
                self?.diskStates[id] = .downloaded
            } catch {
                guard !Task.isCancelled else { return }
                self?.diskStates[id] = .failed(MlxModelLoader.describe(error))
            }
            guard !Task.isCancelled else { return }
            self?.downloadTasks[id] = nil
        }
    }

    /// After an on-demand `load(_:)` that was downloading ends - success, failure mid-download,
    /// or cancellation by an unload - set the disk row from what's actually on the filesystem so
    /// it never sticks on "downloading".
    func reconcileDiskStateAfterLoad(_ id: String) {
        guard diskStates[id]?.isDownloading == true else { return }
        diskStates[id] = MlxModelLoader.isDownloadedOnDisk(id) ? .downloaded : .notDownloaded
    }

    /// Delete a model's local files (and free it from memory if it happens to be loaded).
    public func deleteFromDisk(_ model: MlxModel) {
        let id = model.id
        downloadTasks[id]?.cancel()
        downloadTasks[id] = nil
        unload(model) // free memory + drop owners if resident; safe no-op otherwise
        MlxModelLoader.removeFromDisk(id)
        diskStates[id] = .notDownloaded
    }
}
