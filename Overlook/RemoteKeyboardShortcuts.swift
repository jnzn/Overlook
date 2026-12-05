import AppKit
import Carbon

// Remote keyboard actions (Settings › Input › Keyboard actions): a shortcut of the operator's
// choosing that, while keys are going to the target, sends a key a Mac keyboard does not have
// (Insert), Ctrl+Alt+Delete, or types the Mac's clipboard. Ported from rcawston/Overlook
// (upstream PR #14) onto locnar's input path: the actions reuse `sendCtrlAltDelete()` and
// `pasteClipboardToRemote(after:)`, and a shortcut may not take one of Overlook's own chords
// (`InputManager.InterceptedChord`). Every action starts with no shortcut, so nothing that
// reaches the target today is taken away until the operator records one.

/// What a remote keyboard shortcut does.
enum RemoteKeyboardAction: String, CaseIterable, Identifiable {
    case insert
    case ctrlAltDelete
    case paste

    var id: String { rawValue }

    var title: String {
        switch self {
        case .insert: return "Send Insert"
        case .ctrlAltDelete: return "Send Ctrl+Alt+Delete"
        case .paste: return "Paste the Mac clipboard to the target"
        }
    }
}

/// A local shortcut: a physical key (by key code, so the same key on every layout) plus exactly
/// the modifiers among ⌃ ⌥ ⇧ ⌘ that were held.
struct RemoteKeyboardShortcut: Codable, Hashable {
    let keyCode: UInt16
    private let modifierFlags: UInt

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifierFlags = modifiers.intersection(InputManager.chordModifiers).rawValue
    }

    var modifiers: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifierFlags).intersection(InputManager.chordModifiers)
    }

    func matches(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        self.keyCode == keyCode && self.modifiers == modifiers.intersection(InputManager.chordModifiers)
    }

    /// How the shortcut is written in menus: "⌃⌥⌘I".
    var displayString: String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        return result + Self.keyName(for: keyCode)
    }

    static func isModifierKey(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_Option, kVK_RightOption,
             kVK_Control, kVK_RightControl, kVK_CapsLock, kVK_Function:
            return true
        default:
            return false
        }
    }

    /// The key's label: a symbol for the keys that have one, else what it types on the current
    /// keyboard layout, e.g. `´` or `=` for the same key.
    static func keyName(for keyCode: UInt16) -> String {
        switch Int(keyCode) {
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Return: return "↩"
        case kVK_ANSI_KeypadEnter: return "⌤"
        case kVK_Tab: return "⇥"
        case kVK_Space: return "Space"
        case kVK_Escape: return "⎋"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_DownArrow: return "↓"
        case kVK_UpArrow: return "↑"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_Help: return "Help"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        default:
            break
        }
        if let character = layoutCharacter(for: keyCode), !character.isEmpty {
            return character.uppercased()
        }
        return "Key \(keyCode)"
    }

    private static func layoutCharacter(for keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
                ?? TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutPointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(layoutPointer).takeUnretainedValue() as Data
        return layoutData.withUnsafeBytes { buffer -> String? in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            var deadKeyState: UInt32 = 0
            let maxLength = 4
            var length = 0
            var characters = [UniChar](repeating: 0, count: maxLength)
            let status = UCKeyTranslate(
                layout,
                keyCode,
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState,
                maxLength,
                &length,
                &characters
            )
            guard status == noErr, length > 0 else { return nil }
            let string = String(utf16CodeUnits: characters, count: length)
            return string.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        }
    }
}

/// The shortcut of each remote keyboard action, the same for every KVM and window on this Mac
/// (`InputPreferences.remoteKeyboardShortcuts`). An action with no entry has no shortcut.
struct RemoteKeyboardShortcuts: Equatable {
    private var assigned: [RemoteKeyboardAction: RemoteKeyboardShortcut] = [:]

    subscript(action: RemoteKeyboardAction) -> RemoteKeyboardShortcut? {
        assigned[action]
    }

    var isEmpty: Bool { assigned.isEmpty }

    func action(forKeyCode keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> RemoteKeyboardAction? {
        guard !assigned.isEmpty else { return nil }
        return RemoteKeyboardAction.allCases.first { self[$0]?.matches(keyCode: keyCode, modifiers: modifiers) == true }
    }

    /// Why `shortcut` cannot be used for `action`, or nil when it can. `layouts` is where
    /// Overlook's own chords are read, as `InputManager` reads them.
    @MainActor
    func validationError(
        for shortcut: RemoteKeyboardShortcut,
        action: RemoteKeyboardAction,
        layouts: ShortcutLayoutSource
    ) -> String? {
        if shortcut.modifiers.intersection([.command, .control, .option]).isEmpty {
            return "Use ⌘, ⌃ or ⌥ in the shortcut."
        }
        if let chord = InputManager.interceptedChord(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers, layouts: layouts) {
            return "\(chord.keysText) is Overlook's shortcut to \(chord.actionTitle.lowercasedFirst)."
        }
        if let other = RemoteKeyboardAction.allCases.first(where: { $0 != action && self[$0] == shortcut }) {
            return "\(shortcut.displayString) is already used to \(other.title.lowercasedFirst)."
        }
        return nil
    }

    mutating func set(_ shortcut: RemoteKeyboardShortcut?, for action: RemoteKeyboardAction) {
        assigned[action] = shortcut
    }

    // MARK: Stored form

    /// A JSON object from action to shortcut, kept as a string so it syncs like the other
    /// settings (`SettingsSync`). Empty when no action has a shortcut.
    var storedString: String {
        guard !assigned.isEmpty else { return "" }
        let stored = Dictionary(uniqueKeysWithValues: assigned.map { ($0.key.rawValue, $0.value) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(stored) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Reads `storedString`. Anything it can't read, and actions it doesn't know, are left out.
    init(storedString: String?) {
        guard let storedString, !storedString.isEmpty,
              let stored = try? JSONDecoder().decode([String: RemoteKeyboardShortcut].self, from: Data(storedString.utf8)) else {
            return
        }
        for (key, shortcut) in stored {
            guard let action = RemoteKeyboardAction(rawValue: key) else { continue }
            assigned[action] = shortcut
        }
    }

    init() {}
}

private extension String {
    var lowercasedFirst: String {
        guard let first else { return self }
        return first.lowercased() + dropFirst()
    }
}
