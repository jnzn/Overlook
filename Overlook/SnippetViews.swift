import SwiftUI
import AppKit

// Settings › Snippets: the list of snippets on the left, the selected one on the right with its
// "Will send" preview, and the escape picker. Also the window's notice while a snippet is typed.

// MARK: - The tab

struct SnippetsSettingsPane: View {
    @ObservedObject var preferences: SnippetPreferences
    @State private var selection: UUID? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(preferences.snippets) { snippet in
                        HStack(spacing: 4) {
                            Text(snippet.displayName)
                                .lineLimit(1)
                            if snippet.isSecret {
                                Image(systemName: "lock.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel("Secret")
                            }
                        }
                        .tag(snippet.id)
                    }
                }
                .listStyle(.bordered)

                HStack(spacing: 0) {
                    Button {
                        selection = preferences.add().id
                    } label: {
                        Image(systemName: "plus")
                            .frame(width: 24, height: 20)
                    }
                    .help("Add a snippet")
                    Button {
                        removeSelected()
                    } label: {
                        Image(systemName: "minus")
                            .frame(width: 24, height: 20)
                    }
                    .disabled(selection == nil)
                    .help("Remove the selected snippet")
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(.top, 4)
            }
            .frame(width: 190)

            if let id = selection, let snippet = preferences.snippet(id: id) {
                SnippetEditor(preferences: preferences, snippet: snippet)
                    .id(id)
            } else {
                VStack(spacing: 6) {
                    Text(preferences.snippets.isEmpty ? "No Snippets" : "No Snippet Selected")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text("A snippet is text Overlook types on the target from Keyboard › Type Snippet. Click + to add one.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
        .frame(width: 680, height: 500)
        .onAppear {
            if selection == nil {
                selection = preferences.snippets.first?.id
            }
        }
    }

    /// Removes the selected snippet and selects the one after it, or the one before at the end.
    private func removeSelected() {
        guard let id = selection, let index = preferences.snippets.firstIndex(where: { $0.id == id }) else { return }
        preferences.remove(id: id)
        let remaining = preferences.snippets
        selection = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
    }
}

// MARK: - One snippet

/// The selected snippet, edited in place: each change is saved at once, except text that doesn't
/// parse, which is not saved (with the escape switch that made it fail) until it is fixed. The
/// snippet keeps its last version that works meanwhile, and the preview says why.
private struct SnippetEditor: View {
    @ObservedObject var preferences: SnippetPreferences
    let snippetID: UUID

    @State private var name: String
    @State private var text: String
    @State private var interpretsEscapes: Bool
    @State private var isSecret: Bool
    @State private var typesSlowly: Bool
    @State private var showingPicker = false
    @StateObject private var textTarget = SnippetTextTarget()

    init(preferences: SnippetPreferences, snippet: Snippet) {
        self.preferences = preferences
        snippetID = snippet.id
        _name = State(initialValue: snippet.name)
        _text = State(initialValue: snippet.text)
        _interpretsEscapes = State(initialValue: snippet.interpretsEscapes)
        _isSecret = State(initialValue: snippet.isSecret)
        _typesSlowly = State(initialValue: snippet.typesSlowly)
    }

    private var parsed: Result<[SnippetStep], SnippetParseError> {
        SnippetParser.parse(text, interpretsEscapes: interpretsEscapes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Name") {
                TextField("Name", text: $name, prompt: Text(Snippet.untitledName))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }

            Text("Text")
            if isSecret {
                SnippetSecureField(text: $text, target: textTarget)
                    .frame(height: 22)
            } else {
                SnippetTextView(text: $text, target: textTarget)
                    .frame(minHeight: 120, maxHeight: 160)
            }

            if interpretsEscapes {
                HStack {
                    Spacer()
                    Button("Insert escape sequence…") {
                        showingPicker = true
                    }
                    .buttonStyle(.link)
                    .popover(isPresented: $showingPicker, arrowEdge: .bottom) {
                        SnippetEscapePicker { sequence in
                            showingPicker = false
                            // Once the popover has gone, so the editor's window is key again
                            // and takes the focus back.
                            DispatchQueue.main.async {
                                textTarget.insert(sequence)
                            }
                        }
                    }
                }
            }

            Toggle("Interpret escape sequences", isOn: $interpretsEscapes)
                .toggleStyle(.checkbox)
                .help("Read \\n, \\t, \\e, \\{F2}, \\{Ctrl+Alt+Del}, \\{wait 1s} and the rest as keys and pauses. Off, the text is typed exactly as written.")
            Toggle("Type slowly (for BIOS and boot screens)", isOn: $typesSlowly)
                .toggleStyle(.checkbox)
                .help("The text is typed more slowly, for screens that drop keys typed at full speed. Keys and pauses are sent as usual.")
            Toggle("Secret (kept in the Keychain)", isOn: $isSecret)
                .toggleStyle(.checkbox)
                .help("The text is kept in the keychain instead of Overlook's settings, and shown as dots.")

            if interpretsEscapes {
                SnippetPreview(parsed: parsed, hidesText: isSecret)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: name) { _, _ in save() }
        .onChange(of: text) { _, _ in save() }
        .onChange(of: interpretsEscapes) { _, _ in save() }
        .onChange(of: isSecret) { _, _ in save() }
        .onChange(of: typesSlowly) { _, _ in save() }
    }

    private func save() {
        guard var snippet = preferences.snippet(id: snippetID) else { return }
        snippet.name = name
        snippet.isSecret = isSecret
        snippet.typesSlowly = typesSlowly
        if case .success = parsed {
            snippet.text = text
            snippet.interpretsEscapes = interpretsEscapes
        }
        preferences.update(snippet)
    }
}

// MARK: - The preview

/// One piece of the "Will send" preview.
enum SnippetPreviewItem: Equatable {
    /// Text, as typed.
    case text(String)
    /// A key or a combination, drawn as a small rounded label.
    case key(String)
    /// A pause, drawn in a warning tint.
    case wait(String)

    /// The pieces for `steps`: a text step's line breaks and tabs as Return and Tab labels, and a
    /// secret snippet's text as dots.
    static func items(for steps: [SnippetStep], hidesText: Bool) -> [SnippetPreviewItem] {
        var items: [SnippetPreviewItem] = []
        for step in steps {
            switch step {
            case .text(let text):
                if hidesText {
                    items.append(.text("••••••••"))
                    continue
                }
                var run = ""
                for character in text {
                    let label: String?
                    switch character {
                    case "\n", "\r\n": label = "Return"
                    case "\t": label = "Tab"
                    default: label = nil
                    }
                    if let label {
                        if !run.isEmpty {
                            items.append(.text(run))
                            run = ""
                        }
                        items.append(.key(label))
                    } else {
                        run.append(character)
                    }
                }
                if !run.isEmpty {
                    items.append(.text(run))
                }
            case .key(_, let label), .chord(_, _, let label):
                items.append(.key(label))
            case .wait(let seconds):
                items.append(.wait("Wait \(seconds.formatted(.number.precision(.fractionLength(0...3)))) s"))
            }
        }
        return items
    }
}

private struct SnippetPreview: View {
    let parsed: Result<[SnippetStep], SnippetParseError>
    let hidesText: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Will send")
                .font(.headline)
            switch parsed {
            case .success(let steps):
                let items = SnippetPreviewItem.items(for: steps, hidesText: hidesText)
                if items.isEmpty {
                    Text("Nothing yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        SnippetFlowLayout(spacing: 4, lineSpacing: 6) {
                            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                                itemView(item)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                    .frame(maxHeight: 120)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
            case .failure(let error):
                Label(error.message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                Text("This text isn't saved until it's fixed; Type Snippet sends the last version that worked.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func itemView(_ item: SnippetPreviewItem) -> some View {
        switch item {
        case .text(let text):
            Text(text)
                .font(.system(.body, design: .monospaced))
        case .key(let label):
            keyLabel(label, tint: .secondary)
        case .wait(let label):
            keyLabel(label, tint: .orange)
        }
    }

    private func keyLabel(_ label: String, tint: Color) -> some View {
        Text(label)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint == .secondary ? Color.primary : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(tint.opacity(0.35)))
    }
}

/// Lays its views out left to right, starting a new line when the next one doesn't fit.
private struct SnippetFlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(of: subviews, maxWidth: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(of: subviews, maxWidth: bounds.width)
        for (index, subview) in subviews.enumerated() {
            let frame = layout.frames[index]
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrangement(of subviews: Subviews, maxWidth: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > maxWidth {
                // Text longer than a line wraps within it.
                size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            }
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: widest, height: y + lineHeight))
    }
}

// MARK: - The text field

/// Where "Insert escape sequence…" puts its sequence: at the insertion point of the snippet's
/// text view, or of its secure field when the snippet is secret, which then has the focus again.
@MainActor
final class SnippetTextTarget: ObservableObject {
    weak var textView: NSTextView?
    weak var secureField: NSSecureTextField?

    func insert(_ sequence: String) {
        if let field = secureField, let window = field.window {
            // A field that is not being edited selects all of its text as it takes the focus;
            // the sequence then goes at the end rather than over the text.
            let wasEditing = field.currentEditor() != nil
            if !wasEditing {
                _ = window.makeFirstResponder(field)
            }
            guard let editor = field.currentEditor() as? NSTextView else { return }
            if !wasEditing {
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            }
            editor.insertText(sequence, replacementRange: editor.selectedRange())
            return
        }
        guard let textView, let window = textView.window else { return }
        // A text view keeps its selection while another view has the focus.
        let range = textView.selectedRange()
        _ = window.makeFirstResponder(textView)
        textView.insertText(sequence, replacementRange: range)
    }
}

/// The snippet's text: a plain, monospaced text view, with none of macOS's substitutions, so
/// what is typed here is what the target gets.
private struct SnippetTextView: NSViewRepresentable {
    @Binding var text: String
    let target: SnippetTextTarget

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.borderType = .bezelBorder
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.string = text
        textView.delegate = context.coordinator
        target.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        target.textView = scrollView.documentView as? NSTextView
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
        }
    }
}

/// A secret snippet's text, as dots.
private struct SnippetSecureField: NSViewRepresentable {
    @Binding var text: String
    let target: SnippetTextTarget

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSSecureTextField {
        let field = NSSecureTextField(string: text)
        field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.delegate = context.coordinator
        target.secureField = field
        return field
    }

    func updateNSView(_ field: NSSecureTextField, context: Context) {
        context.coordinator.text = $text
        target.secureField = field
        if field.stringValue != text {
            field.stringValue = text
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

// MARK: - The escape picker

/// The popover of "Insert escape sequence…": keys, common combinations, a recorder for any other
/// key or combination, a pause, a backslash and a Unicode character. Choosing one hands its
/// sequence to `onInsert`.
private struct SnippetEscapePicker: View {
    let onInsert: (String) -> Void

    private enum Mode {
        case list
        case recording
        case unicode
    }

    @State private var mode: Mode = .list

    var body: some View {
        Group {
            switch mode {
            case .list:
                list
            case .recording:
                SnippetKeyRecorderView(onRecorded: onInsert, onCancel: { mode = .list })
            case .unicode:
                SnippetUnicodeEntry(onInsert: onInsert, onCancel: { mode = .list })
            }
        }
        .frame(width: 300)
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                header("Keys")
                ForEach(SnippetEscapeCatalog.keys) { row($0) }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 4) {
                    ForEach(SnippetEscapeCatalog.functionKeys) { item in
                        Button(item.title) { onInsert(item.sequence) }
                            .controlSize(.small)
                            .help(item.sequence)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)

                header("Combinations")
                subheader("Windows")
                ForEach(SnippetEscapeCatalog.windows) { row($0) }
                subheader("Linux")
                ForEach(SnippetEscapeCatalog.linux) { row($0) }
                subheader("Mac")
                ForEach(SnippetEscapeCatalog.mac) { row($0) }
                actionRow("Other key or combination…") { mode = .recording }

                header("Other")
                row(SnippetEscapeCatalog.pause)
                row(SnippetEscapeCatalog.backslash)
                actionRow("Unicode character…") { mode = .unicode }
            }
            .padding(.vertical, 8)
        }
        .frame(height: 440)
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .padding(.horizontal, 8)
            .padding(.top, 6)
    }

    private func subheader(_ title: String) -> some View {
        Text(title)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 2)
    }

    private func row(_ item: SnippetEscapeItem) -> some View {
        Button {
            onInsert(item.sequence)
        } label: {
            HStack {
                Text(item.title)
                Spacer()
                Text(item.sequence)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func actionRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// "Other key or combination…": the next key pressed, with the modifiers held, becomes `\{…}`.
/// Every key press goes here while it waits, ⌘Q and Tab included.
private struct SnippetKeyRecorderView: View {
    let onRecorded: (String) -> Void
    let onCancel: () -> Void

    @State private var monitor: Any? = nil
    @State private var unknownKey = false

    var body: some View {
        VStack(spacing: 10) {
            Text("Press a key or combination")
                .font(.headline)
            Text(unknownKey
                 ? "Overlook can't send that key. Try another."
                 : "Hold the modifiers (⌃ ⌥ ⇧ ⌘) and press the key. Modifiers alone aren't recorded.")
                .font(.caption)
                .foregroundStyle(unknownKey ? Color.red : Color.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Cancel", action: onCancel)
        }
        .padding(16)
        .onAppear {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if let sequence = SnippetKeyRecorder.sequence(
                    keyCode: event.keyCode,
                    modifiers: event.modifierFlags,
                    isISOKeyboard: InputManager.lastKeyboardIsISO()
                ) {
                    onRecorded(sequence)
                } else {
                    unknownKey = true
                }
                return nil
            }
        }
        .onDisappear {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }
    }
}

/// "Unicode character…": a hexadecimal code, shown as its character, inserted as `\u{…}`.
private struct SnippetUnicodeEntry: View {
    let onInsert: (String) -> Void
    let onCancel: () -> Void

    @State private var hex = ""

    private var scalar: Unicode.Scalar? {
        SnippetParser.unicodeScalar(hex: hex)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Unicode character")
                .font(.headline)
            HStack {
                TextField("Hexadecimal code, like e9", text: $hex)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit(insert)
                Text(scalar.map { String(Character($0)) } ?? " ")
                    .font(.title2)
                    .frame(minWidth: 28)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Insert", action: insert)
                    .keyboardShortcut(.defaultAction)
                    .disabled(scalar == nil)
            }
        }
        .padding(16)
    }

    private func insert() {
        guard let sequence = SnippetEscapeCatalog.unicodeSequence(hex: hex) else { return }
        onInsert(sequence)
    }
}

// MARK: - The window's notice

/// A snippet being typed into the target: its name, and Stop, which ends it and any queued
/// behind it.
struct SnippetProgressView: View {
    let name: String
    let onStop: () -> Void

    static func title(for name: String) -> String {
        "Typing \u{201C}\(name)\u{201D}"
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "keyboard")
                .foregroundStyle(.secondary)
                .font(.title3)
            Text(Self.title(for: name))
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Button("Stop", action: onStop)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        .frame(maxWidth: 420)
    }
}
