# Changelog

All notable changes to the Mispher app are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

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
