# Changelog

All notable changes to the Mispher app are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- **Steps that ran at the same time are marked `∥N`.** A round's read-only tools (reads, `grep`,
  `git_*`) now run concurrently, so the timeline says which ones were a group - three chips each
  taking 0.1s otherwise look exactly like three sequential calls, when the round actually cost one
  wait instead of three. A step that ran on its own is unchanged.

### Fixed

- **A tool's output reaches the chip it belongs to.** The timeline attached a result to the most
  recent unfinished chip with the same name, which was unambiguous only while a round's tools ran
  one at a time. With three `read_file` calls open at once it was a coin flip. Steps are now keyed
  to the tool call, so results, streamed progress and failures land on the right chip.

## [1.1.0] - 2026-08-06

### Added

- **A Cache tab, for the prefill cache nothing used to show you.** The agent's prompt is the same
  at the start of every turn, so its processed form is saved and reused - on disk too, which is why
  a relaunch answers quickly instead of pausing first. That cache lives in `~/.cache`, outside the
  app, and had no readout and no way to clear it; on this machine it had grown to 359 MB with a
  single 260 MB file. The new tab shows what each model is holding, lets you delete one model's
  cache or all of it, and sets two limits: snapshots per model, and a total size. Turning the
  cache off no longer means living with whatever it already wrote.
- **The agent can inspect files, read git history, search your Mac, and run shell commands - once
  you turn them on.** Text tools, Git, System and Shell were listed in Settings - Middleware but
  never actually registered, so six of that pane's ten toggles moved nothing. They are wired up
  now, and ship **off**: they reach outside the conversation, and they work in your home folder,
  so switching them on should be a decision rather than a default. A new **Agent tools** step in
  setup offers them in one place, and Settings - Middleware now lists only capabilities the app can
  really run. Each tool still asks before it runs, and shell commands that could destroy data are
  blocked outright.

### Changed

- **The Ask agent's planner defaults to LFM2.5 2.6B (8-bit) instead of the 8B-A1B MoE.** ~2.9 GB
  rather than ~9 GB: a first run that completes on any Apple Silicon Mac without a long download
  and without the planner competing with everything else for memory. The 2.6B reasons before
  answering and runs its full 128k context, so the trade is size, not capability class. The MoE
  remains one pick away in Settings - Ask, and existing installs keep whatever planner they have
  already got.

- **Mandarin transcription moves from Parakeet CTC zh-CN to Paraformer-large (zh).** FluidAudio
  deleted the CTC zh-CN model in 0.15.x for being experimental, so the two Chinese rows now run
  Paraformer: a non-autoregressive SANM encoder with a CIF predictor and a parallel decoder, all on
  the ANE. FluidAudio measures it at 2.12% CER on AISHELL-1 against 3.09% for the multilingual
  alternative, and the download drops from ~1.1 GB to ~0.2 GB (int8) or ~0.4 GB (fp16). The two rows
  are now int8 and fp16 rather than int8 and fp32, and a saved selection of either old row carries
  over to the matching precision instead of silently reverting to the English default.

  Paraformer joins its character tokens directly and only emits a space for a SentencePiece word
  boundary, so the CJK space-collapsing pass the CTC decoder needed is gone - it would have eaten
  the legitimate space in mixed Chinese/Latin output.

  The old `parakeet-ctc-*` bundle is not removed automatically; delete it from Settings before
  updating, or remove it by hand from `~/Library/Application Support/FluidAudio/Models`.

- **FluidAudio 0.15.0 -> 0.15.5**, pinned exactly. Besides the model swap this brings a repaired
  Nemotron multilingual tokenizer on download, removal of chunk-seam word drops and duplicates in
  offline transcription, a cold-start fix in the native-Swift mel front-end, and a rebuilt download
  stack with resumable transfers and pre-cache artifact validation. The requirement is now
  `exactVersion` rather than `upToNextMajorVersion`: this library has removed public API in a patch
  release, so a floating requirement is not safe here.

## [1.0.6] - 2026-08-05

### Fixed

- **The setup window no longer opens far taller than the screen.** On first launch the Welcome /
  setup wizard was created around 2600pt tall - hanging well off the bottom of the display - and only
  snapped to its intended size a runloop turn later, so setup began with an oversized window that
  jumped into place. A SwiftUI `Window` can never be smaller than its content's minimum size, and
  SwiftUI measures that minimum height at the narrowest width the content will accept; because the
  wizard's root was fully flexible, the welcome hero's 36pt type collapsed into a ~114pt-wide column
  and wrapped into a ~2600pt-tall stack, which AppKit then had to honour. The root now declares its
  real minimum width, and the window's default size is derived from the same values the window is
  locked to instead of a hardcoded 750, so the wizard opens at the correct size on every display.

- **Bluetooth headphones no longer break recording.** Connecting or disconnecting a headset left
  recording wedged: the overlay sat on "Listening…" recognizing nothing, and only relaunching the
  app recovered. `AVAudioEngine` stops itself when the audio hardware is reconfigured and never
  restarts - nothing was watching for that, so the microphone tap simply went quiet for the rest of
  the session. Capture now watches for hardware changes on three fronts (the engine's own
  configuration-change notification, CoreAudio device and default-input listeners, and a watchdog
  for stalls that arrive with no notification at all) and rebuilds itself on the microphone you
  chose. It rebuilds only when it has to - a rebuild costs a fraction of a second of speech, so a
  recording that is still running on the right microphone is left alone no matter what else on the
  machine is being plugged in. A device that is merely slow to settle costs a moment of silence
  rather than the session; one that genuinely cannot be recovered now ends the recording with an
  error instead of waiting forever on audio that is never coming.
- **The microphone you picked is no longer swapped for a Bluetooth headset mid-recording.** macOS
  makes a freshly connected headset the default input, and capture used to quietly fall back to the
  default whenever the chosen device could not be bound. So starting a recording on the built-in
  microphone could still end up going through the headset's low-quality hands-free mic - and using
  that mic is what drops the headset out of A2DP and degrades whatever it is playing. Your choice is
  now honoured or reported, never downgraded behind your back. Note this covers audio quality while
  a recording is running: when Mispher is idle it holds no microphone open at all, so a headset that
  sounds worse the moment it connects, with no recording in progress, is not something the app is
  doing.
- **Fixed a crash when the input hardware changed underneath a recording.** The microphone tap was
  installed with a cached format that can disagree with the live hardware after a device change -
  a headset switching the input to its 16 kHz hands-free mic is exactly that - which raises an
  Objective-C exception that no Swift error handling can catch and takes the app down with it.
  The tap now follows the bus's real format instead.

## [1.0.5] - 2026-07-07

### Fixed

A pre-ship bug-review sweep: 56 fixes across the app, plus one follow-up. Highlights:

- **Recording stability.** Rapid start/stop/resume (or a shortcut racing the silence auto-end)
  could double-start the audio engine and crash the app; sessions now can't double-finalize or
  route a transcript to the wrong surface after an error.
- **Chat.** Pressing Stop while a tool-approval card was up permanently wedged the conversation;
  deleting or clearing a conversation mid-answer resurrected it. Errors mid-answer now surface
  in the bubble instead of being swallowed.
- **Settings fields.** The custom-dictionary Triggers field and the MCP Environment / Headers /
  Arguments fields normalized on every keystroke and were effectively impossible to type into;
  they now commit on Enter or focus loss. Text typed after a {{TRANSCRIPT}} pill in prompt
  fields is no longer silently dropped.
- **Shortcuts.** Key-chord bindings (e.g. Option+Space) misfired on the OS key auto-repeat -
  Trigger toggled rapidly while held and long-press/hold delays never fired; config changes made
  while a recorder pill was capturing were dropped; two shortcut recorders could capture the
  same chord.
- **Dynamic Island.** A pending tool call could be silently auto-approved while the notch was
  off screen (the countdown now pauses whenever the panel is hidden); clicks near the notch
  misfired on multi-monitor setups; an open chat collapsed on display changes; opening a past
  conversation from the session list popped the dictation overlay with the previous session's
  transcript.
- **Models.** Interrupted downloads no longer show as installed; picking a slow-loading model
  then a fast one can't leave the wrong engine active; a crashed llama-server relaunches on the
  next use; MCP server subprocesses no longer leak on settings changes.
- **Responsiveness.** Text insertion and rewrite no longer freeze the UI on Accessibility calls;
  long translations are no longer cut off mid-sentence; assorted clipboard, overlay, and status
  polish.

## [1.0.4] - 2026-06-30

### Changed

- **Auto-end on silence is on by default, after 2.5s.** New installs now finish a Trigger or
  Hold-and-release recording automatically once speech pauses for 2.5 seconds (previously off, with a
  1.6s length). Existing installs keep their current choice; both are adjustable in Settings.

## [1.0.3] - 2026-06-30

### Changed

- **Updated default settings for new installs.**
  - Voice modes (Transcribe / Rewrite / Translate) now use the **Floating** overlay by default, and it
    follows the mouse pointer.
  - **Ask** now uses its own overlay style by default - the **Dynamic Island** - distinct from the
    voice modes.
  - The **Rewrite** and **Translate** models default to **LFM2.5 1.2B Instruct (8-bit)**.
  - The Ask agent's **vision model** defaults to **None** (the planner runs without a VLM until you
    pick one in Settings - Ask).
  - The radial dial stays on and AI dictation cleanup stays off by default.

  Existing installs keep any settings you have already changed.

## [1.0.2] - 2026-06-30

### Fixed

- **Granting microphone access in onboarding now works.** The app runs with the Hardened Runtime
  (required for notarization), which gates the microphone behind the
  `com.apple.security.device.audio-input` entitlement. It was missing - there was no entitlements
  file at all - so macOS blocked the mic and the grant had no effect. Added an app entitlements file
  with that entitlement, plus `com.apple.security.automation.apple-events` so the Ask agent can drive
  Apple Notes. The onboarding Microphone row also gained an "Open Settings" link to recover when
  access was denied earlier (macOS only shows the prompt once).

## [1.0.1] - 2026-06-30

### Packaging

- **Homebrew cask.** Mispher is now installable as a prebuilt, signed + notarized app:
  ```sh
  brew install --cask dsaad68/tap/mispher
  ```
  Each release attaches `Mispher.dmg` to the GitHub Release and bumps the cask formula automatically.
- **Depends on the published DeepAgents-swift package.** The public repo now resolves
  [DeepAgents-swift](https://github.com/dsaad68/deepagents-swift) as a Swift package (pinned to 0.2.4)
  instead of shipping a vendored copy. Local development is unchanged.

## [1.0] - 2026-06-26

### Added

- **Radial mode picker (the "dial").** A radial menu for switching modes, summoned by a hotkey, with
  an editable on-screen layout and size. The onboarding flow gained a fork that teaches the control,
  and window surfacing was improved so the menu and the main window come forward reliably.
- **About pane in Settings.** Shows the Mispher and DeepAgents-swift versions, a link to the
  DeepAgents-swift docs, and author/website links.

### Notes

- Built on the [DeepAgents-swift](https://github.com/dsaad68/deepagents-swift) framework (then
  vendored at `./DeepAgents`, 0.2.3; resolved as a Swift package from 1.0.1 onward).
