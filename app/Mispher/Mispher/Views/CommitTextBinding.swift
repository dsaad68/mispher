import SwiftUI

/// Wraps a text field so its canonical `value` is parsed and committed on submit, focus loss,
/// and disappear - never per keystroke. Normalizing bindings (split on commas, key=value pairs)
/// otherwise re-format the text under the caret on every character, snapping away separators
/// and making the field impossible to type into.
///
/// While focused, the user edits a local draft string; `parse` only bites on commit. External
/// changes to `value` re-render immediately while the field is idle (the draft is nil, so the
/// getter reads `format(value)`), and never clobber active typing (the draft shadows them
/// until commit).
struct CommitTextBinding<Value: Equatable, Content: View>: View {
    @Binding var value: Value
    let format: (Value) -> String
    let parse: (String) -> Value
    @ViewBuilder let content: (Binding<String>) -> Content

    /// nil = not editing; the field displays `format(value)`.
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        content(Binding(
            get: { draft ?? format(value) },
            set: { draft = $0 }
        ))
        .focused($focused)
        .onSubmit(commit)
        .onChange(of: focused) { _, isFocused in
            if !isFocused { commit() }
        }
        .onDisappear(perform: commit)
    }

    private func commit() {
        guard let text = draft else { return }
        let parsed = parse(text)
        if parsed != value { value = parsed }
        draft = nil // re-display the canonical, normalized form
    }
}
