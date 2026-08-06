import DeepAgentsMLX
import Foundation
@testable import Mispher
import Testing

/// ``PrefixCacheSettings``: the defaults a first launch gets, what a stored choice reads back as,
/// and - the reason this type exists at all - that constructing it configures the store.
///
/// Serialized because `push()` writes ``PrefixKVStore``'s process-global limits, and reset in
/// `deinit` so one case cannot leak a limit into the next.
@Suite(.serialized)
@MainActor
final class PrefixCacheSettingsTests {
    private let suiteName = "mispher.tests.prefixcache.\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    deinit {
        PrefixKVStore.isEnabledOverride = nil
        PrefixKVStore.maxSnapshotsPerModel = 6
        PrefixKVStore.maxTotalBytes = 4 << 30
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    @Test func unsetKeysGiveTheShippingDefaults() {
        let settings = PrefixCacheSettings(defaults: defaults)
        #expect(settings.isEnabled)
        #expect(settings.snapshotsPerModel == PrefixCacheSettings.defaultSnapshotsPerModel)
        #expect(settings.maxGigabytes == PrefixCacheSettings.defaultMaxGigabytes)
    }

    @Test func storedChoicesReadBackVerbatim() {
        defaults.set(false, forKey: "mispher.prefixCacheEnabled")
        defaults.set(2, forKey: "mispher.prefixCacheSnapshotsPerModel")
        defaults.set(0.5, forKey: "mispher.prefixCacheMaxGigabytes")

        let settings = PrefixCacheSettings(defaults: defaults)

        #expect(!settings.isEnabled)
        #expect(settings.snapshotsPerModel == 2)
        #expect(settings.maxGigabytes == 0.5)
    }

    @Test func aStoredCapOfZeroSurvivesAsUnlimited() {
        // The unset-key guard has to distinguish "never set" from a deliberate 0, or choosing
        // "no limit" would silently be replaced by the 4 GB default on the next launch.
        defaults.set(0.0, forKey: "mispher.prefixCacheMaxGigabytes")

        let settings = PrefixCacheSettings(defaults: defaults)

        #expect(settings.maxGigabytes == 0)
        #expect(PrefixKVStore.maxTotalBytes == 0)
    }

    @Test func aStoredDisableSurvives() {
        // Same trap on the other side: `bool(forKey:)` returns false for a missing key, so the
        // guard is what keeps the cache on by default while still honouring a stored `false`.
        defaults.set(false, forKey: "mispher.prefixCacheEnabled")
        _ = PrefixCacheSettings(defaults: defaults)
        #expect(PrefixKVStore.isEnabledOverride == false)
    }

    @Test func constructingTheSettingsConfiguresTheStore() {
        PrefixKVStore.isEnabledOverride = nil
        defaults.set(3, forKey: "mispher.prefixCacheSnapshotsPerModel")
        defaults.set(2.0, forKey: "mispher.prefixCacheMaxGigabytes")

        _ = PrefixCacheSettings(defaults: defaults)

        // The regression guard for the app having never touched the store: it used to run on
        // whatever DEEPAGENTS_PREFIX_KV said, with the user's settings ignored entirely.
        #expect(PrefixKVStore.isEnabledOverride == true)
        #expect(PrefixKVStore.maxSnapshotsPerModel == 3)
        #expect(PrefixKVStore.maxTotalBytes == 2 << 30)
    }

    @Test func changingALimitPushesItThrough() {
        let settings = PrefixCacheSettings(defaults: defaults)

        settings.maxGigabytes = 2
        #expect(PrefixKVStore.maxTotalBytes == 2 << 30)

        settings.snapshotsPerModel = 4
        #expect(PrefixKVStore.maxSnapshotsPerModel == 4)

        settings.isEnabled = false
        #expect(PrefixKVStore.isEnabledOverride == false)
    }

    @Test func aNonsenseSnapshotCountClampsRatherThanDisablingTheCache() {
        defaults.set(0, forKey: "mispher.prefixCacheSnapshotsPerModel")
        let settings = PrefixCacheSettings(defaults: defaults)
        #expect(settings.snapshotsPerModel == 1)
    }
}
