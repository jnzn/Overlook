import Foundation
import AppKit
import Security

// Snippets (Keyboard › Type Snippet): named texts kept on this Mac for every KVM and typed into
// the target on request. With escape sequences on, a snippet can also press keys and combinations
// and pause between them. Text goes out the way a paste does (`hid/print`), keys over the HID
// socket, one step after another.

// MARK: - Snippet

/// One snippet. A secret one's text is kept in the keychain (`SnippetSecretStore`), never in the
/// defaults, and is never shown in a menu, a list or the log.
struct Snippet: Identifiable, Equatable {
    let id: UUID
    var name: String
    /// Typed as it is: never trimmed, unlike a paste.
    var text: String
    /// `\n`, `\{F2}`, `\{wait 1s}` and the rest are read as escape sequences (`SnippetParser`).
    /// Off, the text is typed exactly as written.
    var interpretsEscapes: Bool
    var isSecret: Bool
    /// Its text steps go with `slow=true` (kvmd types them more slowly), for BIOS and boot screens
    /// that drop keys typed at full speed. Key steps are sent as always.
    var typesSlowly: Bool

    init(
        id: UUID = UUID(),
        name: String,
        text: String = "",
        interpretsEscapes: Bool = true,
        isSecret: Bool = false,
        typesSlowly: Bool = false
    ) {
        self.id = id
        self.name = name
        self.text = text
        self.interpretsEscapes = interpretsEscapes
        self.isSecret = isSecret
        self.typesSlowly = typesSlowly
    }

    static let untitledName = "Untitled Snippet"

    /// The name, or "Untitled Snippet" when it has none.
    var displayName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.untitledName : name
    }

    /// What Keyboard › Type Snippet lists: the name, with a lock after a secret one's.
    var menuTitle: String {
        isSecret ? "\(displayName) 🔒" : displayName
    }

    /// The steps typing it takes, or the reason its text can't be typed.
    var parsed: Result<[SnippetStep], SnippetParseError> {
        SnippetParser.parse(text, interpretsEscapes: interpretsEscapes)
    }

    /// Whether there is anything to type: the text parses and has at least one step.
    var canBeTyped: Bool {
        guard case .success(let steps) = parsed else { return false }
        return !steps.isEmpty
    }
}

// MARK: - Steps

/// One thing a snippet does on the target, in order.
enum SnippetStep: Equatable {
    /// Typed through `hid/print`. Its `\n` and `\t` are typed as Return and Tab.
    case text(String)
    /// One key pressed and released: kvmd's name for it (a Web `KeyboardEvent.code`), and how the
    /// snippet wrote it, for the preview.
    case key(code: String, label: String)
    /// The modifiers pressed in order, then the key; all released in reverse order.
    case chord(modifiers: [String], key: String, label: String)
    /// A pause, in seconds, at most `SnippetParser.maxWaitSeconds`.
    case wait(seconds: Double)

    /// The keys a key or combination step presses, in order; empty for text and pauses.
    var keyCodes: [String] {
        switch self {
        case .key(let code, _): return [code]
        case .chord(let modifiers, let key, _): return modifiers + [key]
        case .text, .wait: return []
        }
    }
}

/// Why a snippet's text can't be typed, and where: the escape sequence at fault.
struct SnippetParseError: Error, Equatable {
    /// Where the sequence starts, in characters from the start of the text (0 is the first).
    let offset: Int
    /// The same place as a line and a column, both counted from 1.
    let line: Int
    let column: Int
    let reason: String

    var message: String {
        "Line \(line), column \(column): \(reason)"
    }
}

// MARK: - Parser

/// Turns a snippet's text into steps. Pure, so the Settings preview and Type Snippet read a
/// snippet the same way.
///
/// With escape sequences on:
/// - `\n` Return, `\t` Tab and `\\` a backslash stay in the text: kvmd's print types `\n` as
///   Enter and `\t` as Tab (`kvmd/keyboard/printer.py`). A line break in the text is a `\n` too.
/// - `\e` Escape and `\b` Backspace are key presses, as kvmd's print skips every other
///   non-printable character.
/// - `\{Name}` presses a named key (`SnippetKeyNames`), `\{Ctrl+Alt+Del}` a combination: every
///   part but the last a modifier, in Windows or Mac spelling, any case.
/// - `\{wait 2s}`, `\{wait 0.5s}`, `\{wait 500ms}` pause, for at most 30 seconds.
/// - `\u{e9}` types the Unicode character with that hexadecimal code.
/// Anything else after a backslash is an error at that backslash.
enum SnippetParser {
    /// A longer pause is cut to this.
    static let maxWaitSeconds: Double = 30

    static func parse(_ text: String, interpretsEscapes: Bool) -> Result<[SnippetStep], SnippetParseError> {
        do {
            return .success(try steps(in: text, interpretsEscapes: interpretsEscapes))
        } catch let error as SnippetParseError {
            return .failure(error)
        } catch {
            preconditionFailure("The snippet parser throws only SnippetParseError, not \(error)")
        }
    }

    static func steps(in text: String, interpretsEscapes: Bool) throws -> [SnippetStep] {
        guard interpretsEscapes else {
            return text.isEmpty ? [] : [.text(text)]
        }
        let characters = Array(text)
        var steps: [SnippetStep] = []
        var pendingText = ""
        func appendStep(_ step: SnippetStep) {
            if !pendingText.isEmpty {
                steps.append(.text(pendingText))
                pendingText = ""
            }
            steps.append(step)
        }

        var index = 0
        while index < characters.count {
            let character = characters[index]
            guard character == "\\" else {
                pendingText.append(character)
                index += 1
                continue
            }
            let start = index
            guard index + 1 < characters.count else {
                throw error(at: start, in: characters, "A backslash at the end needs a character after it. \\\\ types a backslash.")
            }
            let next = characters[index + 1]
            switch next {
            case "n":
                pendingText.append("\n")
                index += 2
            case "t":
                pendingText.append("\t")
                index += 2
            case "\\":
                pendingText.append("\\")
                index += 2
            case "e":
                appendStep(.key(code: "Escape", label: "Esc"))
                index += 2
            case "b":
                appendStep(.key(code: "Backspace", label: "Backspace"))
                index += 2
            case "u":
                guard index + 2 < characters.count, characters[index + 2] == "{" else {
                    throw error(at: start, in: characters, "\\u needs a hexadecimal code in braces, like \\u{e9}.")
                }
                let (hex, end) = try braced(openingAt: index + 2, escapeAt: start, in: characters)
                guard let scalar = unicodeScalar(hex: hex) else {
                    throw error(at: start, in: characters, "\"\(hex)\" is not the hexadecimal code of a Unicode character.")
                }
                pendingText.unicodeScalars.append(scalar)
                index = end
            case "{":
                let (content, end) = try braced(openingAt: index + 1, escapeAt: start, in: characters)
                appendStep(try step(for: content, escapeAt: start, in: characters))
                index = end
            default:
                throw error(at: start, in: characters, "\\\(next) is not an escape sequence. \\\\ types a backslash.")
            }
        }
        if !pendingText.isEmpty {
            steps.append(.text(pendingText))
        }
        return steps
    }

    /// The Unicode scalar with the hexadecimal code `hex` (one to six digits), or nil.
    static func unicodeScalar(hex: String) -> Unicode.Scalar? {
        let digits = hex.trimmingCharacters(in: .whitespaces)
        guard (1...6).contains(digits.count), digits.allSatisfy(\.isHexDigit),
              let value = UInt32(digits, radix: 16) else { return nil }
        return Unicode.Scalar(value)
    }

    /// What is between the brace at `open` and the next `}` on the same line, and the index after
    /// that brace.
    private static func braced(openingAt open: Int, escapeAt start: Int, in characters: [Character]) throws -> (String, Int) {
        var index = open + 1
        while index < characters.count {
            let character = characters[index]
            if character == "}" {
                return (String(characters[(open + 1)..<index]), index + 1)
            }
            if character.isNewline { break }
            index += 1
        }
        throw error(at: start, in: characters, "This { has no } after it on the same line.")
    }

    /// The step for what was in `\{…}`: a pause, a key, or a combination.
    private static func step(for content: String, escapeAt start: Int, in characters: [Character]) throws -> SnippetStep {
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            throw error(at: start, in: characters, "\\{} is empty. Put a key, a combination or a pause in the braces, like \\{F2}, \\{Ctrl+Alt+Del} or \\{wait 1s}.")
        }
        if trimmed.lowercased().hasPrefix("wait") {
            return .wait(seconds: try waitSeconds(trimmed, escapeAt: start, in: characters))
        }

        let parts = trimmed.split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard !parts.contains(where: \.isEmpty) else {
            throw error(at: start, in: characters, "\"\(trimmed)\" has an empty part. Join keys with one +, like Ctrl+Alt+Del.")
        }
        var codes: [String] = []
        for (position, part) in parts.enumerated() {
            guard let code = SnippetKeyNames.code(for: part) else {
                throw error(at: start, in: characters, "\"\(part)\" is not a key name Overlook knows.")
            }
            if position < parts.count - 1, !SnippetKeyNames.isModifier(part) {
                throw error(at: start, in: characters, "\"\(part)\" is not a modifier. Only the last key of a combination can be one that isn't Ctrl, Alt, Shift or Win/Cmd.")
            }
            codes.append(code)
        }
        guard let key = codes.last else {
            throw error(at: start, in: characters, "\\{} is empty.")
        }
        // A modifier named twice is pressed once, and never as the key as well.
        var modifiers: [String] = []
        for code in codes.dropLast() where code != key && !modifiers.contains(code) {
            modifiers.append(code)
        }
        return modifiers.isEmpty ? .key(code: key, label: trimmed) : .chord(modifiers: modifiers, key: key, label: trimmed)
    }

    /// The seconds of `wait 2s`, `wait 0.5s`, `wait 500ms` or `wait 2`, at most `maxWaitSeconds`.
    private static func waitSeconds(_ content: String, escapeAt start: Int, in characters: [Character]) throws -> Double {
        var amount = content.dropFirst("wait".count).trimmingCharacters(in: .whitespaces).lowercased()
        var unitsPerSecond = 1.0
        if amount.hasSuffix("ms") {
            amount = String(amount.dropLast(2))
            unitsPerSecond = 1000
        } else if amount.hasSuffix("s") {
            amount = String(amount.dropLast())
        }
        guard let value = Double(amount.trimmingCharacters(in: .whitespaces)), value.isFinite, value > 0 else {
            throw error(at: start, in: characters, "\"\(content)\" is not a pause. Write it as \\{wait 2s} or \\{wait 0.5s}.")
        }
        return min(value / unitsPerSecond, maxWaitSeconds)
    }

    private static func error(at offset: Int, in characters: [Character], _ reason: String) -> SnippetParseError {
        var line = 1
        var column = 1
        for character in characters.prefix(offset) {
            if character.isNewline {
                line += 1
                column = 1
            } else {
                column += 1
            }
        }
        return SnippetParseError(offset: offset, line: line, column: column, reason: reason)
    }
}

// MARK: - Key names

/// The key names `\{…}` accepts, matched without regard to case or spaces, and kvmd's name for
/// each key (a Web `KeyboardEvent.code`, as kvmd's `WEB_TO_EVDEV` has it).
enum SnippetKeyNames {
    /// Every modifier name, Windows and Mac spellings alike, to the left-hand key. Win, Cmd,
    /// Command, Meta and Super are all the GUI key.
    static let modifiers: [String: String] = [
        "ctrl": "ControlLeft", "control": "ControlLeft", "⌃": "ControlLeft",
        "alt": "AltLeft", "option": "AltLeft", "opt": "AltLeft", "⌥": "AltLeft",
        "shift": "ShiftLeft", "⇧": "ShiftLeft",
        "win": "MetaLeft", "windows": "MetaLeft", "cmd": "MetaLeft", "command": "MetaLeft",
        "meta": "MetaLeft", "super": "MetaLeft", "⌘": "MetaLeft",
    ]

    /// The names a recorded key is written with, by kvmd's name for it; any other key is written
    /// with kvmd's own name.
    private static let preferredNames: [String: String] = {
        var names: [String: String] = [
            "Escape": "Esc", "Enter": "Return", "Tab": "Tab", "Backspace": "Backspace",
            "Delete": "Del", "Insert": "Insert", "Home": "Home", "End": "End",
            "PageUp": "PageUp", "PageDown": "PageDown",
            "ArrowUp": "Up", "ArrowDown": "Down", "ArrowLeft": "Left", "ArrowRight": "Right",
            "Space": "Space", "PrintScreen": "PrintScreen", "Pause": "Pause",
            "ScrollLock": "ScrollLock", "CapsLock": "CapsLock", "NumLock": "NumLock",
            "ContextMenu": "Menu",
            "Minus": "-", "Equal": "=", "BracketLeft": "[", "BracketRight": "]",
            "Semicolon": ";", "Quote": "'", "Comma": ",", "Period": ".", "Slash": "/",
            "Backquote": "`", "Backslash": "\\",
            "ControlLeft": "Ctrl", "AltLeft": "Alt", "ShiftLeft": "Shift", "MetaLeft": "Win",
        ]
        for number in 1...24 {
            names["F\(number)"] = "F\(number)"
        }
        for letter in "ABCDEFGHIJKLMNOPQRSTUVWXYZ" {
            names["Key\(letter)"] = String(letter)
        }
        for digit in 0...9 {
            names["Digit\(digit)"] = "\(digit)"
        }
        return names
    }()

    /// kvmd's names for the keys a snippet can press.
    private static let codes: [String] = {
        var codes: [String] = [
            "Escape", "Enter", "Tab", "Backspace", "Delete", "Insert", "Home", "End", "PageUp", "PageDown",
            "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Space", "PrintScreen", "Pause",
            "ScrollLock", "CapsLock", "NumLock", "ContextMenu",
            "Minus", "Equal", "BracketLeft", "BracketRight", "Semicolon", "Quote", "Comma", "Period",
            "Slash", "Backquote", "Backslash", "IntlBackslash", "IntlYen", "IntlRo",
            "ControlLeft", "ControlRight", "AltLeft", "AltRight", "ShiftLeft", "ShiftRight", "MetaLeft", "MetaRight",
            "Numpad0", "Numpad1", "Numpad2", "Numpad3", "Numpad4", "Numpad5", "Numpad6", "Numpad7",
            "Numpad8", "Numpad9", "NumpadDecimal", "NumpadMultiply", "NumpadAdd", "NumpadSubtract",
            "NumpadDivide", "NumpadEnter",
        ]
        codes.append(contentsOf: (1...24).map { "F\($0)" })
        codes.append(contentsOf: "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map { "Key\($0)" })
        codes.append(contentsOf: (0...9).map { "Digit\($0)" })
        return codes
    }()

    /// Every other name a key goes by, to kvmd's name for it.
    private static let aliases: [String: String] = [
        "esc": "Escape", "return": "Enter", "⏎": "Enter", "↩": "Enter", "⇥": "Tab",
        "bksp": "Backspace", "⌫": "Backspace", "del": "Delete", "⌦": "Delete", "ins": "Insert",
        "pgup": "PageUp", "pgdn": "PageDown",
        "up": "ArrowUp", "down": "ArrowDown", "left": "ArrowLeft", "right": "ArrowRight",
        "↑": "ArrowUp", "↓": "ArrowDown", "←": "ArrowLeft", "→": "ArrowRight",
        "spacebar": "Space", "prtsc": "PrintScreen", "prtscn": "PrintScreen", "sysrq": "PrintScreen",
        "break": "Pause", "menu": "ContextMenu", "apps": "ContextMenu",
        "-": "Minus", "=": "Equal", "[": "BracketLeft", "]": "BracketRight", ";": "Semicolon",
        "'": "Quote", ",": "Comma", ".": "Period", "/": "Slash", "`": "Backquote", "\\": "Backslash",
    ]

    private static let keys: [String: String] = {
        var keys: [String: String] = [:]
        for code in SnippetKeyNames.codes {
            keys[SnippetKeyNames.normalized(code)] = code
        }
        // `preferredNames` runs from kvmd's name to the written name, so its key is the code.
        for (code, name) in SnippetKeyNames.preferredNames {
            keys[SnippetKeyNames.normalized(name)] = code
        }
        for (name, code) in SnippetKeyNames.aliases {
            keys[name] = code
        }
        return keys
    }()

    static func normalized(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: " ", with: "")
    }

    /// kvmd's name for the key `name` names, or nil when it names none.
    static func code(for name: String) -> String? {
        let key = normalized(name)
        return modifiers[key] ?? keys[key]
    }

    static func isModifier(_ name: String) -> Bool {
        modifiers[normalized(name)] != nil
    }

    /// The name a key is written with in `\{…}`.
    static func name(forCode code: String) -> String {
        preferredNames[code] ?? code
    }
}

// MARK: - Recording a key for the escape picker

/// "Other key or combination…" in the escape picker: the `\{…}` sequence for a key pressed on
/// this Mac, with the modifiers held, in the order Ctrl, Alt, Shift, Cmd.
enum SnippetKeyRecorder {
    static func sequence(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isISOKeyboard: Bool) -> String? {
        guard let code = InputManager.glkvmKey(forMacKeyCode: keyCode, isISOKeyboard: isISOKeyboard) else { return nil }
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("Ctrl") }
        if modifiers.contains(.option) { parts.append("Alt") }
        if modifiers.contains(.shift) { parts.append("Shift") }
        if modifiers.contains(.command) { parts.append("Cmd") }
        parts.append(SnippetKeyNames.name(forCode: code))
        return "\\{" + parts.joined(separator: "+") + "}"
    }
}

// MARK: - The escape picker's items

/// One item of the escape picker: what it is called and the sequence it inserts.
struct SnippetEscapeItem: Identifiable, Equatable {
    let title: String
    let sequence: String

    var id: String { sequence }
}

/// What Settings › Snippets › Insert escape sequence… offers, by group.
enum SnippetEscapeCatalog {
    static let keys: [SnippetEscapeItem] = [
        SnippetEscapeItem(title: "Return", sequence: "\\n"),
        SnippetEscapeItem(title: "Tab", sequence: "\\t"),
        SnippetEscapeItem(title: "Escape", sequence: "\\e"),
        SnippetEscapeItem(title: "Backspace", sequence: "\\b"),
    ]

    static let functionKeys: [SnippetEscapeItem] = (1...12).map {
        SnippetEscapeItem(title: "F\($0)", sequence: "\\{F\($0)}")
    }

    static let windows: [SnippetEscapeItem] = combinations(["Ctrl+Alt+Del", "Win+R", "Win+L", "Alt+F4", "Ctrl+Shift+Esc"])
    static let linux: [SnippetEscapeItem] = combinations(["Ctrl+Alt+T", "Ctrl+Alt+F2"])
    static let mac: [SnippetEscapeItem] = combinations(["Cmd+Space", "Cmd+Q"])

    static let pause = SnippetEscapeItem(title: "Pause", sequence: "\\{wait 1s}")
    static let backslash = SnippetEscapeItem(title: "A backslash", sequence: "\\\\")

    /// Every fixed item, for the tests.
    static var all: [SnippetEscapeItem] {
        keys + functionKeys + windows + linux + mac + [pause, backslash]
    }

    /// The sequence for the Unicode character with the hexadecimal code `hex`, or nil when it
    /// names none.
    static func unicodeSequence(hex: String) -> String? {
        guard let scalar = SnippetParser.unicodeScalar(hex: hex) else { return nil }
        return "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
    }

    private static func combinations(_ titles: [String]) -> [SnippetEscapeItem] {
        titles.map { SnippetEscapeItem(title: $0, sequence: "\\{\($0)}") }
    }
}

// MARK: - Sending

/// What typing a snippet needs from its session. `InputManager` is the real one.
@MainActor
protocol SnippetOutput: AnyObject {
    /// Types `text` through the device's `hid/print`, after any paste already queued, with
    /// `slow=true` when `slowly`. True once all of it is typed; false when it was stopped or
    /// failed.
    func typeSnippetText(_ text: String, slowly: Bool) async -> Bool
    /// Presses `keys` in order over the HID socket and releases them in reverse, in line with
    /// every other key. True once the releases have gone out; false when nothing could be sent.
    func pressSnippetKeys(_ keys: [String]) async -> Bool
    /// Waits `seconds`, or less when the run is stopped.
    func pauseSnippet(seconds: Double) async
}

/// Runs snippets one at a time, and each one's steps strictly in order: a step starts only once
/// the one before it is done. A step that fails ends the run. `cancelAll` (Stop, a disconnect,
/// view only) ends the run under way and drops the ones queued behind it.
@MainActor
final class SnippetRunner {
    private var tail: Task<Void, Never>?
    private var runs: [UUID: Task<Void, Never>] = [:]
    /// Told a snippet's name as its run starts, and nil once no run is left.
    var onRunning: ((String?) -> Void)?

    /// True when no snippet is queued or being typed.
    var isIdle: Bool { runs.isEmpty }

    /// Queues `steps` behind any snippet already queued; its text steps are typed slowly when
    /// `typesSlowly` (`TypingPace`). The task ends when the run is done, has failed, or was
    /// stopped, after `onEnd` has been told which.
    @discardableResult
    func enqueue(
        _ steps: [SnippetStep],
        name: String,
        typesSlowly: Bool = false,
        to output: SnippetOutput,
        log: SessionLog,
        onEnd: ((JobOutcome) -> Void)? = nil
    ) -> Task<Void, Never> {
        let previous = tail
        let id = UUID()
        let task = Task { [weak self] in
            await previous?.value
            var outcome = JobOutcome.stopped
            if !Task.isCancelled {
                self?.onRunning?(name)
                outcome = await Self.run(steps, typesSlowly: typesSlowly, to: output, log: log)
            }
            self?.runs[id] = nil
            if self?.runs.isEmpty == true {
                self?.onRunning?(nil)
            }
            onEnd?(outcome)
        }
        runs[id] = task
        tail = task
        return task
    }

    /// Stops the snippet being typed and every one queued.
    func cancelAll() {
        for task in runs.values {
            task.cancel()
        }
        runs.removeAll()
        tail = nil
        onRunning?(nil)
    }

    private static func run(_ steps: [SnippetStep], typesSlowly: Bool, to output: SnippetOutput, log: SessionLog) async -> JobOutcome {
        for (index, step) in steps.enumerated() {
            guard !Task.isCancelled else {
                log.notice(.hid, "Snippet stopped before step \(index + 1) of \(steps.count)")
                return .stopped
            }
            let done: Bool
            switch step {
            case .text(let text):
                done = await output.typeSnippetText(text, slowly: typesSlowly)
            case .key, .chord:
                done = await output.pressSnippetKeys(step.keyCodes)
            case .wait(let seconds):
                await output.pauseSnippet(seconds: seconds)
                done = true
            }
            guard done else {
                if Task.isCancelled {
                    log.notice(.hid, "Snippet stopped during step \(index + 1) of \(steps.count)")
                    return .stopped
                }
                log.warning(.hid, "Snippet ended: step \(index + 1) of \(steps.count) could not be sent")
                return .failed("step \(index + 1) of \(steps.count) could not be sent")
            }
        }
        return .finished
    }
}

extension InputManager: SnippetOutput {}

// MARK: - Where secret text is kept

/// Where a secret snippet's text is kept, by the snippet's id. The app uses the login keychain;
/// the test host and the tests keep it in memory (`InMemorySnippetSecrets`).
protocol SnippetSecretStore {
    func text(for id: UUID) -> String?
    func setText(_ text: String, for id: UUID)
    func deleteText(for id: UUID)
}

/// One generic-password item per secret snippet, like the KVM passwords
/// (`DevicePasswordStore`).
struct KeychainSnippetSecrets: SnippetSecretStore {
    private static let service = (Bundle.main.bundleIdentifier ?? "Overlook") + ".snippet"

    private static func baseQuery(_ id: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
        ]
    }

    func text(for id: UUID) -> String? {
        var query = Self.baseQuery(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            if status != errSecItemNotFound {
                print("Keychain read failed for snippet \(id.uuidString): \(status)")
            }
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    func setText(_ text: String, for id: UUID) {
        let data = Data(text.utf8)
        let query = Self.baseQuery(id)
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrLabel as String] = "Overlook snippet"
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        if status != errSecSuccess {
            print("Keychain write failed for snippet \(id.uuidString): \(status)")
        }
    }

    func deleteText(for id: UUID) {
        SecItemDelete(Self.baseQuery(id) as CFDictionary)
    }
}

/// Secret snippet text kept in memory only, for the test host and the tests.
final class InMemorySnippetSecrets: SnippetSecretStore {
    private(set) var texts: [UUID: String] = [:]

    func text(for id: UUID) -> String? {
        texts[id]
    }

    func setText(_ text: String, for id: UUID) {
        texts[id] = text
    }

    func deleteText(for id: UUID) {
        texts.removeValue(forKey: id)
    }
}
