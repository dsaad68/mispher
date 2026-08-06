import DeepAgentsMLX
import SwiftUI

/// Settings panel for the on-disk prefill cache: whether it runs, how much room it may take, and
/// what it is holding right now, with per-model and whole-store deletion.
///
/// The cache is pure derived state - deleting it costs a few seconds of prefill on the next turn
/// and nothing else - but it lives in `~/.cache`, outside the app's container, and a single base
/// snapshot can run to hundreds of megabytes. Which is exactly why it needs a pane: nothing else
/// in the app would ever show the user that space or offer it back.
struct PrefixCacheView: View {
    @Environment(TranscriptionViewModel.self) private var vm

    /// Snapshot counts worth offering. A field would invite numbers that only cost disk without
    /// helping - the useful range here is small and discrete.
    private let snapshotOptions: [(value: Int, label: String)] = [
        (2, "2"), (4, "4"), (6, "6"), (8, "8"), (12, "12")
    ]

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB]
        return formatter
    }()

    private static func size(_ bytes: Int64) -> String {
        byteFormatter.string(fromByteCount: bytes)
    }

    var body: some View {
        @Bindable var vm = vm

        VStack(alignment: .leading, spacing: 18) {
            enableSection(vm: vm)
            limitsSection(vm: vm)
            usageSection
        }
        .task { await vm.prefixCache.refresh() }
    }

    // MARK: - Sections

    private func enableSection(vm: TranscriptionViewModel) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: "Prefill cache")

            Text(
                "The agent's prompt - its instructions and tool list - is the same at the start of "
                    + "every turn, so its processed form is saved and reused instead of being "
                    + "recomputed. Saving it to disk means a relaunch skips that work too."
            )
            .font(.sans(11.5))
            .foregroundStyle(Palette.fg2)
            .fixedSize(horizontal: false, vertical: true)

            SettingsCard {
                SettingToggleRow(
                    title: "Save prefilled prompts to disk",
                    subtitle: "Off keeps the speed-up within a single run and writes nothing. "
                        + "Anything already saved stays until you remove it below.",
                    isOn: Binding(
                        get: { vm.prefixCache.isEnabled },
                        set: { vm.prefixCache.isEnabled = $0 }
                    )
                )
            }
        }
    }

    private func limitsSection(vm: TranscriptionViewModel) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: "Limits")
            SettingsCard {
                SettingsRow(
                    title: "Snapshots per model",
                    subtitle: "Each model keeps its own, so switching between two models doesn't "
                        + "leave both slow."
                ) {
                    GlassSegmented(
                        options: snapshotOptions,
                        selection: Binding(
                            get: { vm.prefixCache.snapshotsPerModel },
                            set: { vm.prefixCache.snapshotsPerModel = $0 }
                        )
                    )
                }
                Hairline()
                SettingsRow(
                    title: "Total size",
                    subtitle: "The oldest snapshots go once the cache passes this. 0 removes the "
                        + "limit. Covers the snapshots, which are all but a fraction of the space."
                ) {
                    capField(vm: vm)
                }
            }
        }
    }

    private var usageSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: "Space used")
            SettingsCard {
                totalRow
                if !vm.prefixCache.inventory.models.isEmpty || vm.prefixCache.inventory.unattributedBytes > 0 {
                    Hairline().opacity(0.5)
                }
                ForEach(vm.prefixCache.inventory.models) { usage in
                    modelRow(usage)
                    Hairline().opacity(0.5)
                }
                if vm.prefixCache.inventory.unattributedBytes > 0 {
                    unattributedRow
                    Hairline().opacity(0.5)
                }
                pathFootnote
            }
        }
    }

    // MARK: - Rows

    private var totalRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Total").font(.sans(12.5, weight: .medium)).foregroundStyle(Palette.fg)
                Text(vm.prefixCache.inventory.models.isEmpty
                    ? "Nothing cached yet. It fills as you use the agent."
                    : "Across \(vm.prefixCache.inventory.models.count) model"
                    + (vm.prefixCache.inventory.models.count == 1 ? "" : "s"))
                    .font(.sans(11))
                    .foregroundStyle(Palette.fg2)
            }
            Spacer(minLength: 8)
            Text(Self.size(vm.prefixCache.inventory.totalBytes))
                .font(.mono(12))
                .foregroundStyle(Palette.warm)
            Button("Clear all") {
                Task { await vm.prefixCache.clearAll() }
            }
            .buttonStyle(GlassPillButtonStyle())
            .disabled(vm.prefixCache.isBusy || vm.prefixCache.inventory.totalBytes == 0)
        }
        .padding(.vertical, 5)
    }

    private func modelRow(_ usage: PrefixKVStore.ModelUsage) -> some View {
        ModelRowLayout(
            title: MlxModel.catalog.first { $0.id == usage.modelID }?.displayName ?? usage.modelID,
            subtitle: "\(usage.snapshotCount) snapshot" + (usage.snapshotCount == 1 ? "" : "s")
                + " · \(usage.traceCount) trace" + (usage.traceCount == 1 ? "" : "s")
        ) {
            HStack(spacing: 10) {
                Text(Self.size(usage.bytes)).font(.mono(11)).foregroundStyle(Palette.fg2)
                Button {
                    Task { await vm.prefixCache.deleteModel(usage.modelID) }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.fg2)
                }
                .buttonStyle(.plain)
                .disabled(vm.prefixCache.isBusy)
                .help("Delete this model's cached prefixes")
            }
        }
    }

    /// Files that name no model - an unreadable header, or a trace from an older build. Shown so
    /// the total adds up rather than appearing to be wrong.
    private var unattributedRow: some View {
        ModelRowLayout(
            title: "Other files",
            subtitle: "\(vm.prefixCache.inventory.unattributedCount) file"
                + (vm.prefixCache.inventory.unattributedCount == 1 ? "" : "s")
                + " that name no model. Removed by Clear all."
        ) {
            Text(Self.size(vm.prefixCache.inventory.unattributedBytes))
                .font(.mono(11))
                .foregroundStyle(Palette.fg2)
        }
    }

    private var pathFootnote: some View {
        Text((vm.prefixCache.directory.path as NSString).abbreviatingWithTildeInPath)
            .font(.mono(10))
            .foregroundStyle(Palette.fg3)
            .textSelection(.enabled)
            .padding(.top, 2)
    }

    /// The numeric-field idiom from the Ask pane's idle timeouts.
    private func capField(vm: TranscriptionViewModel) -> some View {
        HStack(spacing: 6) {
            TextField(
                "",
                value: Binding(
                    get: { vm.prefixCache.maxGigabytes },
                    set: { vm.prefixCache.maxGigabytes = max(0, $0) }
                ),
                format: .number
            )
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: 44)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.05)))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Palette.border, lineWidth: 0.75)
            )
            Text("GB").font(.system(size: 11.5)).foregroundStyle(Palette.fg2)
        }
    }
}
