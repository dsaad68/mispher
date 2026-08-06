import DeepAgents
import Foundation
@testable import Mispher
import Testing

/// Seeding ``MispherDeepAgent/defaultDisabledMiddleware`` into the stored policy.
///
/// The awkward part is existing installs. `AgentToolPolicy` decodes every field with
/// `decodeIfPresent ?? default`, so a stored `disabledMiddleware: []` - which is what every install
/// before this change has - is indistinguishable from a deliberate "nothing disabled". A new
/// default on the type could never reach them. Hence the separate one-shot marker, and hence these
/// tests: the seed has to arrive exactly once, and never come back.
@MainActor
struct AgentToolPolicySeedingTests {
    /// A defaults domain per test, so nothing here can touch the running app's real settings.
    private func scratchDefaults() -> UserDefaults {
        let suite = "mispher.tests.policy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func store(_ policy: AgentToolPolicy, in defaults: UserDefaults) throws {
        let data = try JSONEncoder().encode(policy)
        defaults.set(data, forKey: TranscriptionViewModel.agentToolPolicyKey)
    }

    @Test func aFreshInstallShipsTheCommandLineCapabilitiesOff() {
        let defaults = scratchDefaults()

        let policy = TranscriptionViewModel.loadAgentToolPolicy(defaults: defaults)

        #expect(policy.disabledMiddleware == MispherDeepAgent.defaultDisabledMiddleware)
        #expect(defaults.object(forKey: TranscriptionViewModel.middlewareDefaultsSeededKey) != nil)
    }

    @Test func anExistingInstallIsMigratedEvenThoughItsStoredSetIsEmpty() throws {
        let defaults = scratchDefaults()
        // Exactly the shape every pre-existing user has on disk.
        try store(AgentToolPolicy(), in: defaults)

        let policy = TranscriptionViewModel.loadAgentToolPolicy(defaults: defaults)

        #expect(policy.disabledMiddleware == MispherDeepAgent.defaultDisabledMiddleware)
        // Written back, so `disabledMiddleware` stays the single source of truth.
        let reloaded = TranscriptionViewModel.loadAgentToolPolicy(defaults: defaults)
        #expect(reloaded.disabledMiddleware == MispherDeepAgent.defaultDisabledMiddleware)
    }

    @Test func theSeedNeverReturnsAfterACapabilityIsTurnedOn() throws {
        let defaults = scratchDefaults()
        var policy = TranscriptionViewModel.loadAgentToolPolicy(defaults: defaults)

        policy.disabledMiddleware.remove("git")
        TranscriptionViewModel.saveAgentToolPolicy(policy, defaults: defaults)

        // Re-seeding here would silently undo the user's choice on every launch.
        let reloaded = TranscriptionViewModel.loadAgentToolPolicy(defaults: defaults)
        #expect(!reloaded.disabledMiddleware.contains("git"))
        #expect(reloaded.disabledMiddleware.contains("shell"))
    }

    @Test func seedingPreservesChoicesTheUserHadAlreadyMade() throws {
        let defaults = scratchDefaults()
        try store(
            AgentToolPolicy(
                disabledMiddleware: ["clipboard"], disabledTools: ["notify"],
                approvals: ["write_file": .deny]
            ),
            in: defaults
        )

        let policy = TranscriptionViewModel.loadAgentToolPolicy(defaults: defaults)

        // The seed adds; it never replaces.
        #expect(policy.disabledMiddleware.contains("clipboard"))
        #expect(policy.disabledMiddleware.isSuperset(of: MispherDeepAgent.defaultDisabledMiddleware))
        #expect(policy.disabledTools == ["notify"])
        #expect(policy.approvals["write_file"] == .deny)
    }

    @Test func theMarkerAloneSuppressesSeeding() {
        let defaults = scratchDefaults()
        // Marker set, no stored policy: someone who was seeded and then reset their settings.
        defaults.set(true, forKey: TranscriptionViewModel.middlewareDefaultsSeededKey)

        let policy = TranscriptionViewModel.loadAgentToolPolicy(defaults: defaults)

        #expect(policy.disabledMiddleware.isEmpty)
    }

    @Test func acorruptStoredPolicyStillGetsTheDefaults() {
        let defaults = scratchDefaults()
        defaults.set(Data("not a policy".utf8), forKey: TranscriptionViewModel.agentToolPolicyKey)

        let policy = TranscriptionViewModel.loadAgentToolPolicy(defaults: defaults)

        #expect(policy.disabledMiddleware == MispherDeepAgent.defaultDisabledMiddleware)
    }
}
