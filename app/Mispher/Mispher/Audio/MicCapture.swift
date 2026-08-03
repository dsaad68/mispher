import AVFoundation

/// One shared microphone capture layer built on `AVAudioEngine`.
///
/// Installs a tap on the input node and forwards each buffer as a `Sendable`
/// `AudioSamples` snapshot to a sink closure. The tap closure captures only the
/// sink (no `self`), so nothing non-`Sendable` crosses the audio-thread boundary.
///
/// Audio configuration changes - a Bluetooth headset connecting or disconnecting, or
/// the default input device switching - tear the input node's unit away mid-capture:
/// the tap silently stops delivering buffers, and any explicit device binding reverts
/// to the system default (which macOS flips to a headset's hands-free mic the moment
/// one connects, degrading capture and forcing the headset into low-quality
/// hands-free mode). While a capture is live the change is observed and the tap +
/// engine are rebuilt from the stored device + sink, so a session survives hot-plugs
/// instead of going mute until the app is restarted.
@MainActor
final class MicCapture {
    private let engine = AVAudioEngine()
    private var tapInstalled = false
    private var configChangeObserver: NSObjectProtocol?
    /// What a live capture needs to rebuild after a configuration change: the chosen
    /// input device (nil/empty = follow the system default) and its sink. `stop()`
    /// clears both, which also stands the observer's rebuild down.
    private var activeDeviceUID: String?
    private var activeSink: (@Sendable (AudioSamples) -> Void)?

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

    /// Start capturing. `onSamples` is called on the realtime audio thread for
    /// every buffer. `deviceUID` selects a specific input device (an empty/unknown/unplugged UID
    /// falls back to the system default).
    func start(deviceUID: String? = nil, onSamples: @escaping @Sendable (AudioSamples) -> Void) throws {
        // Defensive against upstream reentrancy: installing a second tap on bus 0 raises an
        // AVAudioEngine NSException (not a catchable Swift error). stop() is idempotent, so a
        // still-live previous capture is torn down and the newest session wins.
        stop()
        activeDeviceUID = deviceUID
        activeSink = onSamples
        observeConfigurationChanges()
        try runCapture()
    }

    func stop() {
        tearDownCapture()
        activeDeviceUID = nil
        activeSink = nil
        if let configChangeObserver {
            NotificationCenter.default.removeObserver(configChangeObserver)
            self.configChangeObserver = nil
        }
    }

    // MARK: - Private

    private func tearDownCapture() {
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engine.isRunning {
            engine.stop()
        }
    }

    /// Bind the chosen device, install the tap, and start the engine. Shared by
    /// `start()` and the configuration-change rebuild.
    private func runCapture() throws {
        guard let sink = activeSink else { return }
        let input = engine.inputNode
        // Route capture to the chosen device before the format is read or the engine starts: the
        // input node's format reflects whichever device its audio unit is bound to. Best-effort -
        // if the device is gone, we keep the system default rather than failing to record.
        if let deviceUID = activeDeviceUID, !deviceUID.isEmpty,
           let deviceID = AudioInputDevices.deviceID(forUID: deviceUID) {
            try? input.auAudioUnit.setDeviceID(deviceID)
        }
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0 else { throw AppError.micUnavailable }

        // Ask the tap for float samples at the device's native rate. A Bluetooth
        // hands-free input can report a non-float native format, and `AudioSamples`
        // drops non-float buffers - capture would run but stay permanently silent.
        let tapFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: format.sampleRate,
            channels: format.channelCount,
            interleaved: false
        ) ?? format

        // The tap block runs on AVAudioEngine's realtime thread, NOT the main
        // actor. It must be @Sendable so it doesn't inherit this method's
        // @MainActor isolation (otherwise Swift's executor check traps when the
        // audio thread invokes it). It captures only the @Sendable sink.
        input.installTap(onBus: 0, bufferSize: 4096, format: tapFormat) { @Sendable buffer, _ in
            if let samples = AudioSamples(buffer: buffer) {
                sink(samples)
            }
        }
        tapInstalled = true
        engine.prepare()
        try engine.start()
    }

    private func observeConfigurationChanges() {
        guard configChangeObserver == nil else { return }
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.handleConfigurationChange() }
        }
    }

    /// A hot-plug tore the input unit away: rebuild capture from the stored device +
    /// sink so the live session keeps flowing on the intended microphone. Re-applying
    /// the device binding matters as much as reinstalling the tap - a reconfigure
    /// silently reverts it to the system default.
    private func handleConfigurationChange() {
        guard activeSink != nil else { return } // not capturing; nothing to rebuild
        tearDownCapture()
        do {
            try runCapture()
        } catch {
            // Best effort: stand capture down cleanly; the next start() rebuilds from scratch.
            stop()
        }
    }
}
