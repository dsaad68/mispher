import AVFoundation
import CoreAudio
import os

/// One microphone capture layer built on `AVAudioEngine`.
///
/// Installs a tap on the input node and forwards each buffer as a `Sendable`
/// `AudioSamples` snapshot to a sink closure. The tap closure captures only the
/// sink (no `self`), so nothing non-`Sendable` crosses the audio-thread boundary.
///
/// ## Surviving audio hardware changes
///
/// A Bluetooth headset connecting or disconnecting reconfigures the audio hardware underneath a
/// live capture. `AVAudioEngine` reacts by stopping *itself* and posting
/// `AVAudioEngineConfigurationChange` - measured: the engine already reports `isRunning == false`
/// by the time the notification arrives, and it never restarts on its own. Nothing observed that,
/// so the tap went quiet, the session sat on "Listening…" forever, and only relaunching the app
/// brought recording back.
///
/// Recovery needs three layers, because no single one covers every case:
///
/// 1. `AVAudioEngineConfigurationChange`, which catches most device hot-plugs. The engine also
///    posts it for its own `start()`, and those arrive with the engine still running (measured) -
///    so only a notification that actually left the engine stopped triggers a rebuild. Rebuilding
///    on the others would tear down and rebuild the graph at the start of every recording.
/// 2. CoreAudio listeners on the device list and the default input device, for hardware changes
///    the engine notification misses.
/// 3. A stall watchdog. Measured: some configuration changes deliver no notification at all and
///    simply stop the buffers - capture stays "running" but permanently silent, which is
///    indistinguishable from a quiet room. If nothing arrives for ``stallTimeout`` the graph is
///    rebuilt, and once ``maxRecoveryAttempts`` rebuilds have failed the session fails loudly
///    through `onFailure` instead of hanging.
///
/// A rebuild is not free: it costs about 190ms of captured speech (measured), so capture only
/// rebuilds when it has to. The hardware listeners fire for *every* audio device on the machine
/// coming or going, most of which have nothing to do with the microphone in use, and rebuilding on
/// those would punch a hole in the transcript every time a display or a headset connected.
///
/// The engine is built per capture and released in ``stop()``, never held while idle, so a
/// long-lived engine can't keep its input node bound to a device that has since disappeared. Note
/// that an idle engine does *not* hold the microphone open - measured:
/// `kAudioDevicePropertyDeviceIsRunningSomewhere` stays false through construction, touching
/// `inputNode`, and `prepare()`, and only `start()` turns it on. So this is hygiene, not what keeps
/// a Bluetooth headset out of its low-quality hands-free profile; capturing from the headset is.
@MainActor
final class MicCapture {
    /// Built per capture, released on ``stop()``. See the note on idle input units above.
    private var engine: AVAudioEngine?
    private var tapInstalled = false

    /// What a live capture needs to rebuild itself: the chosen input device (nil/empty = follow
    /// the system default), the sink, and how to report giving up. ``stop()`` clears all three,
    /// which is also what stands the observers and the watchdog down.
    private var activeDeviceUID: String?
    private var activeSink: (@Sendable (AudioSamples) -> Void)?
    private var onFailure: ((Error) -> Void)?

    /// The device the live graph was built against: the chosen one when pinned, otherwise whatever
    /// was the system default at the time. Comparing it against what CoreAudio reports now is how
    /// ``deviceBindingIsStale`` tells "our microphone moved" from "an unrelated device was plugged
    /// in". Recorded rather than read back off the input unit, because an unpinned unit reports an
    /// internal id (measured: 125 while the default input was 81) that matches no real device.
    private var boundDeviceID: AudioDeviceID?

    private var configChangeObserver: NSObjectProtocol?
    private var hardwareListener: AudioObjectPropertyListenerBlock?
    private var watchdog: Task<Void, Never>?
    /// A rebuild waiting to run, so a burst of notifications produces one rebuild instead of one
    /// each. One hardware change fires several (the device list and the default input, at least),
    /// and each arrives as its own hop onto the main actor - sequentially, never nested - so a
    /// plain "am I already rebuilding?" flag would let every one of them through.
    private var pendingRebuild: Task<Void, Never>?
    /// Consecutive rebuilds that did not restore audio, either because the graph would not build
    /// or because it built and stayed silent. Reset the moment buffers flow again.
    private var recoveryAttempts = 0
    /// Why the last rebuild failed, so giving up reports that instead of a generic message.
    private var lastRebuildError: Error?

    /// How capture is flowing: how many buffers have ever arrived, and when the last one did.
    /// Written from the realtime audio thread and read by the watchdog on the main actor, hence
    /// the lock rather than plain properties.
    private struct Flow {
        var buffers = 0
        var lastArrival = Date.distantPast
    }

    private let flow = OSAllocatedUnfairLock(initialState: Flow())
    /// ``Flow/buffers`` as of the last graph build, so a stall check can distinguish "audio came
    /// back" from "the rebuild started an engine that produces nothing". Comparing timestamps
    /// alone cannot: every rebuild refreshes the timestamp, which would clear the failure counter
    /// forever and leave a dead capture rebuilding in a silent loop instead of reporting failure.
    private var buffersAtLastBuild = 0

    /// How long capture may go without a single buffer before it counts as stalled. Comfortably
    /// longer than a normal buffer interval (~100ms at 4096 frames / 48kHz) so ordinary jitter
    /// never trips it.
    private static let stallTimeout: TimeInterval = 2.5
    /// How many rebuilds a stalled capture gets before it is reported as failed.
    private static let maxRecoveryAttempts = 3

    /// Current microphone authorization, without prompting. Drives the onboarding/settings status.
    static func permissionGranted() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// Ask for microphone access (prompts once on first use). Returns whether granted.
    func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    /// Start capturing. `onSamples` is called on the realtime audio thread for every buffer.
    /// `deviceUID` selects a specific input device; empty or nil follows the system default.
    ///
    /// `onFailure` runs on the main actor when capture dies and cannot be recovered. The caller
    /// owns the session and must end it there - the sink will never be called again, so a caller
    /// that ignores this waits forever on audio that is not coming.
    func start(
        deviceUID: String? = nil,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onFailure: @escaping (Error) -> Void = { _ in }
    ) throws {
        // Defensive against upstream reentrancy: installing a second tap on bus 0 raises an
        // AVAudioEngine NSException (not a catchable Swift error). stop() is idempotent, so a
        // still-live previous capture is torn down and the newest session wins.
        stop()
        activeDeviceUID = deviceUID
        activeSink = onSamples
        self.onFailure = onFailure
        do {
            try runCapture()
        } catch {
            stop() // never leave half-built state behind for the next start()
            throw error
        }
        observeHardwareChanges()
        startWatchdog()
    }

    func stop() {
        watchdog?.cancel()
        watchdog = nil
        pendingRebuild?.cancel()
        pendingRebuild = nil
        removeObservers()
        tearDownCapture()
        engine = nil
        boundDeviceID = nil
        activeDeviceUID = nil
        activeSink = nil
        onFailure = nil
        recoveryAttempts = 0
        lastRebuildError = nil
    }

    // MARK: - Building and tearing down the graph

    private func tearDownCapture() {
        guard let engine else { return }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engine.isRunning {
            engine.stop()
        }
    }

    /// Build the capture graph: fresh engine, bind the chosen device, install the tap, start.
    /// Shared by ``start()`` and every rebuild.
    ///
    /// `pinDevice` is only ever false on the retry described in ``rebuild()``, and only when the
    /// chosen device is already the system default - so capture still comes from the same
    /// hardware either way.
    private func runCapture(pinDevice: Bool = true) throws {
        guard let sink = activeSink else { return }

        // A new engine every time. Reusing one keeps its input node bound to whatever device it
        // first saw - which after a hot-plug may be gone - and Apple's contract after a
        // configuration change is to reconfigure, not to resume.
        let engine = AVAudioEngine()
        self.engine = engine
        observeConfigurationChanges(of: engine)
        let input = engine.inputNode

        // Route capture to the chosen device before the format is read or the engine starts: the
        // input node's format reflects whichever device its audio unit is bound to.
        boundDeviceID = AudioInputDevices.defaultInputDeviceID()
        if pinDevice, let deviceUID = activeDeviceUID, !deviceUID.isEmpty {
            // An explicit choice is honoured or refused, never silently downgraded. The old
            // fallback to the system default is what let a Bluetooth headset hijack a session that
            // asked for the built-in mic: macOS makes a freshly connected headset the default
            // input, so falling back both captured through the headset's low-quality hands-free
            // mic and forced the headset out of A2DP, degrading everything it was playing.
            guard let deviceID = AudioInputDevices.deviceID(forUID: deviceUID) else {
                throw AppError.micDeviceUnavailable
            }
            do {
                try input.auAudioUnit.setDeviceID(deviceID)
            } catch {
                throw AppError.micDeviceUnavailable
            }
            boundDeviceID = deviceID
        }

        // Only a pre-flight check that there is a usable input at all - the tap below deliberately
        // does NOT reuse this format.
        guard input.outputFormat(forBus: 0).channelCount > 0 else { throw AppError.micUnavailable }

        // `format: nil` means "whatever this bus actually is", and passing nil rather than a format
        // we measured ourselves is load-bearing. `outputFormat(forBus:)` is a cached value that can
        // disagree with the live hardware after a device change - a Bluetooth headset switching the
        // input to its 16kHz hands-free mic is exactly that - and handing `installTap` a format
        // that disagrees raises `required condition is false: format.sampleRate ==
        // inputHWFormat.sampleRate`. That is an Objective-C exception, not a Swift error: it cannot
        // be caught, and it takes the whole app down. Reproduced here on a stale cached format.
        //
        // The tap block runs on AVAudioEngine's realtime thread, NOT the main actor. It must be
        // @Sendable so it doesn't inherit this method's @MainActor isolation (otherwise Swift's
        // executor check traps when the audio thread invokes it). It captures only the @Sendable
        // sink and the flow counter. `AudioSamples` carries each buffer's own sample rate onward,
        // so the pipeline follows the hardware wherever it lands.
        let flow = self.flow
        input.installTap(onBus: 0, bufferSize: 4096, format: nil) { @Sendable buffer, _ in
            flow.withLock { $0.buffers += 1; $0.lastArrival = Date() }
            if let samples = AudioSamples(buffer: buffer) {
                sink(samples)
            }
        }
        tapInstalled = true
        engine.prepare()
        try engine.start()
        // Give the fresh graph a full stall window before the watchdog may judge it, and record
        // the buffer count it starts from so recovery can tell "audio resumed" from "still dead".
        buffersAtLastBuild = flow.withLock { $0.lastArrival = Date(); return $0.buffers }
    }

    /// Queue a rebuild, collapsing everything that asks for one in the same instant into a single
    /// pass. Every trigger goes through here rather than calling ``rebuild()`` directly, because a
    /// single hardware change announces itself several times over and each announcement is its own
    /// main-actor hop.
    private func scheduleRebuild() {
        guard activeSink != nil, pendingRebuild == nil else { return }
        pendingRebuild = Task { @MainActor [weak self] in
            // Long enough to gather the notifications one hot-plug produces, short enough to be
            // inaudible next to the ~190ms the rebuild itself costs.
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled else { return }
            self.pendingRebuild = nil
            guard self.activeSink != nil else { return }
            self.rebuild()
        }
    }

    /// Rebuild a live capture in place. Only ever reached from ``scheduleRebuild()``, so it never
    /// overlaps another rebuild.
    private func rebuild() {
        guard activeSink != nil else { return }

        // Count the attempt before making it. A rebuild that throws and a rebuild that succeeds
        // into silence are the same failure from the caller's seat - audio still isn't arriving -
        // and both have to walk the budget down, or a capture that can never work again either
        // rebuilds in a silent loop forever or dies on its first unlucky moment.
        recoveryAttempts += 1
        guard recoveryAttempts <= Self.maxRecoveryAttempts else {
            fail(lastRebuildError ?? AppError.micUnavailable)
            return
        }

        // Mark where this attempt starts, whether or not it goes on to succeed. The next stall
        // check asks "has any audio arrived since we last tried?", and if this only moved on
        // success, then after any audio had ever flowed the answer would be permanently yes: the
        // attempt counter would reset on every tick and a capture that can never be rebuilt would
        // retry forever in silence instead of reporting. Measured that way: 68 failed rebuilds,
        // no error, session still sitting on "Listening…".
        buffersAtLastBuild = flow.withLock { $0.buffers }

        tearDownCapture()
        do {
            try runCapture()
        } catch {
            lastRebuildError = error
            // A pinned input unit is measurably more fragile across hardware changes than one left
            // to follow the system default: the same change that leaves a pinned unit unable to
            // start (`kAudioUnitErr_FormatNotSupported`) is absorbed transparently when the unit
            // follows the default. When the device we asked for *is* the current default, dropping
            // the pin captures from that exact same hardware - so it is worth one retry before
            // giving up, and it is never a silent switch to a different microphone.
            if chosenDeviceIsSystemDefault, (try? runCapture(pinDevice: false)) != nil { return }
            // Deliberately no `fail()` here. Audio hardware is briefly unavailable while it
            // settles - a headset takes a moment to finish arriving, and the device it displaced
            // can be missing in the meantime - so ending the recording on the first failed attempt
            // would throw the session away over a blip. A failed build leaves the last-arrival
            // timestamp untouched, so the watchdog's next poll (~500ms) tries again, and the
            // attempt budget above is what eventually gives up.
        }
    }

    /// Whether the chosen device is the one macOS would pick anyway - i.e. whether capture can drop
    /// the explicit pin without changing which microphone it actually listens to.
    private var chosenDeviceIsSystemDefault: Bool {
        guard let deviceUID = activeDeviceUID, !deviceUID.isEmpty else { return true }
        guard let chosen = AudioInputDevices.deviceID(forUID: deviceUID) else { return false }
        return chosen == AudioInputDevices.defaultInputDeviceID()
    }

    /// Whether the running graph is still bound to the microphone it ought to be using. This is
    /// what keeps an unrelated hot-plug from costing the user a word: the device notifications
    /// can't say *which* device changed, so capture asks whether its own binding still holds.
    private var deviceBindingIsStale: Bool {
        guard let boundDeviceID else { return true }
        if let deviceUID = activeDeviceUID, !deviceUID.isEmpty {
            // Pinned: stale once the chosen device is gone, or came back under a new id.
            return AudioInputDevices.deviceID(forUID: deviceUID) != boundDeviceID
        }
        // Following the system default: the input node binds to whichever device was default when
        // it was created and does not follow later changes, so a new default does need a rebuild.
        return AudioInputDevices.defaultInputDeviceID() != boundDeviceID
    }

    /// Capture is dead and not coming back. Tear everything down, then tell the caller - it owns
    /// the session and has to end it, because the sink will never fire again.
    private func fail(_ error: Error) {
        let report = onFailure // stop() clears it, so copy first
        stop()
        report?(error)
    }

    // MARK: - Noticing that the hardware moved

    private func observeConfigurationChanges(of engine: AVAudioEngine) {
        if let configChangeObserver {
            NotificationCenter.default.removeObserver(configChangeObserver)
        }
        // Registered per engine instance, since every rebuild creates a new one.
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.handleConfigurationChange() }
        }
    }

    /// A hardware reconfiguration stopped the engine: rebuild onto the intended device so the live
    /// session keeps flowing instead of going quiet until the app is restarted.
    private func handleConfigurationChange() {
        guard activeSink != nil else { return } // not capturing; nothing to rebuild
        // The engine posts this for its own start() too, and those arrive with it still running.
        // Only a change that actually stopped the engine has torn capture down.
        guard engine?.isRunning != true else { return }
        scheduleRebuild()
    }

    /// CoreAudio-level device changes, which reach us for hardware the engine notification misses
    /// and arrive sooner than the watchdog would notice. Registered only while a capture is live.
    private func observeHardwareChanges() {
        guard hardwareListener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.handleHardwareChange() }
        }
        hardwareListener = listener
        for selector in Self.monitoredSelectors {
            var address = Self.systemAddress(selector)
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, nil, listener
            )
        }
    }

    /// The device list or the default input changed - somewhere on the machine. These fire for
    /// every audio device coming or going, so most of them are none of our business.
    private func handleHardwareChange() {
        guard activeSink != nil else { return }
        // A running graph still bound to the right microphone is already doing the right thing.
        // Rebuilding it anyway costs ~190ms of speech (measured: ten device add/removes during a
        // capture pinned to an untouched built-in mic dropped 1.7s of audio, 16% of the window),
        // which is a hole in the transcript at exactly the moment someone plugs in a headset.
        guard engine?.isRunning != true || deviceBindingIsStale else { return }
        scheduleRebuild()
    }

    private func removeObservers() {
        if let configChangeObserver {
            NotificationCenter.default.removeObserver(configChangeObserver)
            self.configChangeObserver = nil
        }
        if let hardwareListener {
            for selector in Self.monitoredSelectors {
                var address = Self.systemAddress(selector)
                AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject), &address, nil, hardwareListener
                )
            }
            self.hardwareListener = nil
        }
    }

    private static let monitoredSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDevices,
        kAudioHardwarePropertyDefaultInputDevice,
    ]

    private static func systemAddress(
        _ selector: AudioObjectPropertySelector
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    // MARK: - Stall watchdog

    /// Some configuration changes stop the buffers without any notification at all (measured), so
    /// polling is the only way to catch them. Rebuild on a stall, and give up loudly rather than
    /// leaving the caller waiting on audio that is never coming.
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, self.activeSink != nil else { return }
                self.checkForStall()
            }
        }
    }

    private func checkForStall() {
        let current = flow.withLock { $0 }
        // Only real buffers since the last build count as recovery - see ``buffersAtLastBuild``.
        if current.buffers > buffersAtLastBuild {
            recoveryAttempts = 0
            lastRebuildError = nil
        }
        guard Date().timeIntervalSince(current.lastArrival) > Self.stallTimeout else { return }
        // ``rebuild()`` owns the attempt budget and the decision to give up, so that a rebuild
        // that throws and one that succeeds into silence are counted the same way.
        scheduleRebuild()
    }
}
