import DeepAgentsMLX
import Foundation
import Observation

/// User control over the on-disk prefill cache: whether it runs, how much room it may take, and
/// what it is holding right now. Persisted in `UserDefaults` and mirrored into ``PrefixKVStore``;
/// edited in the Cache settings tab.
///
/// Unlike ``DeepAgentSettings``, whose target is an object handed over later, this one's target is
/// a process global - so it pushes from `init` rather than waiting to be wired. Before this
/// existed the app never touched the store at all and simply ran on whatever the
/// `DEEPAGENTS_PREFIX_KV` environment variable happened to say.
@MainActor
@Observable
final class PrefixCacheSettings {
    private static let enabledKey = "mispher.prefixCacheEnabled"
    private static let snapshotsKey = "mispher.prefixCacheSnapshotsPerModel"
    private static let capKey = "mispher.prefixCacheMaxGigabytes"

    static let defaultSnapshotsPerModel = 6
    static let defaultMaxGigabytes = 4.0

    /// Injected so the defaults and their unset-key handling are testable without touching the
    /// running app's own domain.
    @ObservationIgnored private let defaults: UserDefaults

    /// Whether prefilled prompts are saved to disk at all. Defaults on: the store already defaults
    /// on via its env kill switch, so an upgrading user must not silently lose it.
    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            push()
        }
    }

    /// Base snapshots kept per model. Lowering it takes effect immediately rather than at the next
    /// save, so the space comes back while the user is still looking at the setting.
    var snapshotsPerModel: Int {
        didSet {
            defaults.set(snapshotsPerModel, forKey: Self.snapshotsKey)
            push()
            reprune()
        }
    }

    /// Ceiling on the snapshots' total size. `0` means no cap.
    var maxGigabytes: Double {
        didSet {
            defaults.set(maxGigabytes, forKey: Self.capKey)
            push()
            reprune()
        }
    }

    /// What the store currently holds, for the Cache pane. Refreshed on appear and after every
    /// mutation.
    private(set) var inventory: PrefixKVStore.Inventory = .empty
    /// True while a scan or a deletion is in flight, so the pane can disable its buttons.
    private(set) var isBusy = false

    /// The store's directory, for the pane's footnote.
    var directory: URL { PrefixKVStore.defaultDirectory }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // `object(forKey:) == nil` throughout: an unset cap read as `0` would silently mean
        // *unlimited*, and an unset count read as `0` would clamp to keeping one snapshot.
        isEnabled = defaults.object(forKey: Self.enabledKey) == nil
            ? true : defaults.bool(forKey: Self.enabledKey)
        snapshotsPerModel = defaults.object(forKey: Self.snapshotsKey) == nil
            ? Self.defaultSnapshotsPerModel : max(1, defaults.integer(forKey: Self.snapshotsKey))
        maxGigabytes = defaults.object(forKey: Self.capKey) == nil
            ? Self.defaultMaxGigabytes : max(0, defaults.double(forKey: Self.capKey))
        push()
    }

    /// Mirror the choices into the store. Called from `init` and on every change.
    private func push() {
        PrefixKVStore.isEnabledOverride = isEnabled
        PrefixKVStore.maxSnapshotsPerModel = snapshotsPerModel
        PrefixKVStore.maxTotalBytes = Int64(maxGigabytes * 1024 * 1024 * 1024)
    }

    /// Re-scan the store. Off the main actor: it reads a header from every file on disk.
    func refresh() async {
        isBusy = true
        defer { isBusy = false }
        inventory = await Task.detached { PrefixKVStore.inventory() }.value
    }

    /// Drop everything cached for one model.
    func deleteModel(_ modelID: String) async {
        isBusy = true
        _ = await Task.detached { PrefixKVStore.removeAll(modelID: modelID) }.value
        isBusy = false
        await refresh()
    }

    /// Empty the store.
    func clearAll() async {
        isBusy = true
        _ = await Task.detached { PrefixKVStore.removeAll() }.value
        isBusy = false
        await refresh()
    }

    /// Apply the new limits now, then show what survived.
    private func reprune() {
        Task {
            await Task.detached { PrefixKVStore.pruneNow() }.value
            await refresh()
        }
    }
}
