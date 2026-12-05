import AppKit
import Foundation
import Testing
@testable import Overlook

// MARK: - Parser

@Suite("Snippet escape sequences")
struct SnippetParserTests {
    private func steps(_ text: String) throws -> [SnippetStep] {
        try SnippetParser.steps(in: text, interpretsEscapes: true)
    }

    private func parseError(_ text: String) -> SnippetParseError? {
        guard case .failure(let error) = SnippetParser.parse(text, interpretsEscapes: true) else { return nil }
        return error
    }

    @Test func withEscapesOffTheWholeTextIsOneStepUntrimmed() throws {
        let text = #"  echo \n \{F2} \q  "# + "\n"
        #expect(try SnippetParser.steps(in: text, interpretsEscapes: false) == [.text(text)])
        #expect(try SnippetParser.steps(in: "", interpretsEscapes: false).isEmpty)
        #expect(try steps("").isEmpty)
    }

    @Test func returnTabAndBackslashStayInTheText() throws {
        #expect(try steps(#"a\nb\tc\\d"#) == [.text("a\nb\tc\\d")])
        // A line break in the text is a \n too, typed as Return by the device.
        #expect(try steps("line one\nline two\n") == [.text("line one\nline two\n")])
        #expect(try steps("  padded  ") == [.text("  padded  ")])
    }

    @Test func escapeAndBackspaceAreKeyPresses() throws {
        #expect(try steps(#"ab\ecd\b"#) == [
            .text("ab"),
            .key(code: "Escape", label: "Esc"),
            .text("cd"),
            .key(code: "Backspace", label: "Backspace"),
        ])
    }

    @Test func namedKeysAnyCase() throws {
        let cases: [(String, String)] = [
            ("F1", "F1"), ("f12", "F12"), ("F13", "F13"), ("F24", "F24"),
            ("Esc", "Escape"), ("Escape", "Escape"), ("Return", "Enter"), ("Enter", "Enter"),
            ("Tab", "Tab"), ("Backspace", "Backspace"), ("Delete", "Delete"), ("Del", "Delete"),
            ("Insert", "Insert"), ("Home", "Home"), ("End", "End"), ("PageUp", "PageUp"),
            ("page down", "PageDown"), ("Up", "ArrowUp"), ("DOWN", "ArrowDown"), ("Left", "ArrowLeft"),
            ("Right", "ArrowRight"), ("Space", "Space"), ("PrintScreen", "PrintScreen"),
            ("Pause", "Pause"), ("Menu", "ContextMenu"), ("A", "KeyA"), ("7", "Digit7"),
        ]
        for (name, code) in cases {
            #expect(try steps("\\{\(name)}") == [.key(code: code, label: name)], "\(name)")
        }
    }

    @Test func combinationsInWindowsSpelling() throws {
        #expect(try steps(#"\{Ctrl+Alt+Del}"#) == [.chord(modifiers: ["ControlLeft", "AltLeft"], key: "Delete", label: "Ctrl+Alt+Del")])
        #expect(try steps(#"\{Win+R}"#) == [.chord(modifiers: ["MetaLeft"], key: "KeyR", label: "Win+R")])
        #expect(try steps(#"\{Shift+F10}"#) == [.chord(modifiers: ["ShiftLeft"], key: "F10", label: "Shift+F10")])
        #expect(try steps(#"\{ctrl + shift + esc}"#) == [.chord(modifiers: ["ControlLeft", "ShiftLeft"], key: "Escape", label: "ctrl + shift + esc")])
    }

    @Test func modifiersInMacSpellingAreTheSameKeys() throws {
        let windows = try steps(#"\{Ctrl+Alt+Shift+Win+K}"#)
        for spelling in ["Control+Option+⇧+Cmd+K", "⌃+Opt+Shift+Command+K", "CTRL+⌥+shift+⌘+K", "ctrl+alt+shift+Meta+K", "Ctrl+Alt+Shift+Super+K"] {
            let mac = try steps("\\{\(spelling)}")
            #expect(mac.map(\.keyCodes) == windows.map(\.keyCodes), "\(spelling)")
        }
        #expect(windows.first?.keyCodes == ["ControlLeft", "AltLeft", "ShiftLeft", "MetaLeft", "KeyK"])
    }

    @Test func aModifierAloneIsOneKey() throws {
        #expect(try steps(#"\{Win}"#) == [.key(code: "MetaLeft", label: "Win")])
        #expect(try steps(#"\{Ctrl+Ctrl+Shift}"#) == [.chord(modifiers: ["ControlLeft"], key: "ShiftLeft", label: "Ctrl+Ctrl+Shift")])
    }

    @Test func pauses() throws {
        #expect(try steps(#"\{wait 2s}"#) == [.wait(seconds: 2)])
        #expect(try steps(#"\{wait 0.5s}"#) == [.wait(seconds: 0.5)])
        #expect(try steps(#"\{Wait 500ms}"#) == [.wait(seconds: 0.5)])
        #expect(try steps(#"\{wait 3}"#) == [.wait(seconds: 3)])
        // Capped at 30 seconds.
        #expect(try steps(#"\{wait 45s}"#) == [.wait(seconds: SnippetParser.maxWaitSeconds)])
        #expect(SnippetParser.maxWaitSeconds == 30)
    }

    @Test func unicodeCharactersAreText() throws {
        #expect(try steps(#"caf\u{e9}!"#) == [.text("café!")])
        #expect(try steps(#"\u{1F600}"#) == [.text("😀")])
        #expect(try steps(#"\u{00E9}\e"#) == [.text("é"), .key(code: "Escape", label: "Esc")])
    }

    @Test func stepsComeOutInOrder() throws {
        let text = #"admin\tsecret\n\{wait 1s}\{Win+R}cmd\n"#
        #expect(try steps(text) == [
            .text("admin\tsecret\n"),
            .wait(seconds: 1),
            .chord(modifiers: ["MetaLeft"], key: "KeyR", label: "Win+R"),
            .text("cmd\n"),
        ])
    }

    @Test func errorsSayWhereAndWhy() throws {
        let unknown = try #require(parseError(#"ab\q"#))
        #expect(unknown.offset == 2)
        #expect(unknown.line == 1)
        #expect(unknown.column == 3)
        #expect(unknown.reason.contains(#"\q"#))
        #expect(unknown.message.hasPrefix("Line 1, column 3: "))

        let secondLine = try #require(parseError("first\n  \\{Foo}"))
        #expect(secondLine.offset == 8)
        #expect(secondLine.line == 2)
        #expect(secondLine.column == 3)
        #expect(secondLine.reason.contains("Foo"))
    }

    @Test func everyKindOfMistakeIsAnError() {
        for text in [
            #"\{F2"#,                    // not closed
            "\\{F2\n}",                  // closed only on the next line
            #"trailing \"#,              // a backslash at the end
            #"\{}"#,                     // empty
            #"\{Ctrl++A}"#,              // an empty part
            #"\{A+B}"#,                  // a key that isn't a modifier before the last
            #"\{Hyper+A}"#,              // an unknown modifier
            #"\{wait}"#,                 // a pause with no length
            #"\{wait -1s}"#,             // a negative pause
            #"\{wait soon}"#,            // a pause that isn't a number
            #"\u00e9"#,                  // \u without braces
            #"\u{110000}"#,              // past the last code point
            #"\u{D800}"#,                // a surrogate
            #"\u{xyz}"#,                 // not hexadecimal
        ] {
            #expect(parseError(text) != nil, "\(text)")
        }
        #expect(parseError(#"\{F2"#)?.offset == 0)
        #expect(parseError(#"ok \{F2"#)?.offset == 3)
    }

    @Test func aSnippetsParseFollowsItsEscapeSwitch() {
        let on = Snippet(name: "x", text: #"\q"#, interpretsEscapes: true)
        let off = Snippet(name: "x", text: #"\q"#, interpretsEscapes: false)
        #expect(!on.canBeTyped)
        #expect(off.canBeTyped)
        #expect(!Snippet(name: "empty").canBeTyped)
    }

    @Test func namesInMenus() {
        #expect(Snippet(name: "Sign in").menuTitle == "Sign in")
        #expect(Snippet(name: "Root password", isSecret: true).menuTitle == "Root password 🔒")
        #expect(Snippet(name: "  ").displayName == "Untitled Snippet")
    }
}

// MARK: - The picker and the preview

@MainActor
@Suite("Snippet picker and preview")
struct SnippetPickerTests {
    @Test func everyPickerItemParses() throws {
        for item in SnippetEscapeCatalog.all {
            let steps = try SnippetParser.steps(in: item.sequence, interpretsEscapes: true)
            #expect(steps.count == 1, "\(item.title)")
        }
        #expect(SnippetEscapeCatalog.keys.map(\.sequence) == [#"\n"#, #"\t"#, #"\e"#, #"\b"#])
        #expect(SnippetEscapeCatalog.functionKeys.count == 12)
        #expect(SnippetEscapeCatalog.windows.map(\.title) == ["Ctrl+Alt+Del", "Win+R", "Win+L", "Alt+F4", "Ctrl+Shift+Esc"])
        #expect(SnippetEscapeCatalog.linux.map(\.title) == ["Ctrl+Alt+T", "Ctrl+Alt+F2"])
        #expect(SnippetEscapeCatalog.mac.map(\.title) == ["Cmd+Space", "Cmd+Q"])
        #expect(SnippetEscapeCatalog.pause.sequence == #"\{wait 1s}"#)
        #expect(SnippetEscapeCatalog.backslash.sequence == #"\\"#)
    }

    @Test func unicodeEntry() throws {
        #expect(SnippetEscapeCatalog.unicodeSequence(hex: "e9") == #"\u{E9}"#)
        #expect(SnippetEscapeCatalog.unicodeSequence(hex: "zz") == nil)
        #expect(SnippetEscapeCatalog.unicodeSequence(hex: "") == nil)
        let sequence = try #require(SnippetEscapeCatalog.unicodeSequence(hex: "1f600"))
        #expect(try SnippetParser.steps(in: sequence, interpretsEscapes: true) == [.text("😀")])
    }

    @Test func recordedKeysBecomeSequencesThatParse() throws {
        #expect(SnippetKeyRecorder.sequence(keyCode: 15, modifiers: [.command], isISOKeyboard: false) == #"\{Cmd+R}"#)
        #expect(SnippetKeyRecorder.sequence(keyCode: 122, modifiers: [], isISOKeyboard: false) == #"\{F1}"#)
        let ctrlAltDel = try #require(SnippetKeyRecorder.sequence(keyCode: 117, modifiers: [.option, .control], isISOKeyboard: false))
        #expect(ctrlAltDel == #"\{Ctrl+Alt+Del}"#)
        #expect(try SnippetParser.steps(in: ctrlAltDel, interpretsEscapes: true).first?.keyCodes == ["ControlLeft", "AltLeft", "Delete"])
        let arrow = try #require(SnippetKeyRecorder.sequence(keyCode: 126, modifiers: [.shift], isISOKeyboard: false))
        #expect(try SnippetParser.steps(in: arrow, interpretsEscapes: true).first?.keyCodes == ["ShiftLeft", "ArrowUp"])
        // Caps Lock and Fn don't count as modifiers of the combination.
        #expect(SnippetKeyRecorder.sequence(keyCode: 0, modifiers: [.capsLock, .function], isISOKeyboard: false) == #"\{A}"#)
        #expect(SnippetKeyRecorder.sequence(keyCode: 255, modifiers: [], isISOKeyboard: false) == nil)
    }

    @Test func thePreviewShowsTextKeysAndPauses() throws {
        let steps = try SnippetParser.steps(in: #"ls\t-la\n\{wait 2s}\{Ctrl+C}"#, interpretsEscapes: true)
        #expect(SnippetPreviewItem.items(for: steps, hidesText: false) == [
            .text("ls"), .key("Tab"), .text("-la"), .key("Return"), .wait("Wait 2 s"), .key("Ctrl+C"),
        ])
    }

    @Test func aSecretsPreviewHidesItsText() throws {
        let steps = try SnippetParser.steps(in: #"hunter2\n\e"#, interpretsEscapes: true)
        let items = SnippetPreviewItem.items(for: steps, hidesText: true)
        #expect(items == [.text("••••••••"), .key("Esc")])
    }

    @Test func theMenuItemNeedsAConnectionAndSomethingToType() {
        let device = Fixtures.device()
        let snippet = Snippet(name: "x", text: "hello")
        #expect(KeyboardCommands.canTypeSnippet(snippet, hasSession: true, connectedDevice: device, isViewOnly: false))
        #expect(!KeyboardCommands.canTypeSnippet(snippet, hasSession: true, connectedDevice: device, isViewOnly: true))
        #expect(!KeyboardCommands.canTypeSnippet(snippet, hasSession: true, connectedDevice: nil, isViewOnly: false))
        #expect(!KeyboardCommands.canTypeSnippet(snippet, hasSession: false, connectedDevice: device, isViewOnly: false))
        #expect(!KeyboardCommands.canTypeSnippet(Snippet(name: "x", text: #"\{Nope}"#), hasSession: true, connectedDevice: device, isViewOnly: false))
        #expect(KeyboardCommands.typeSnippetTitle == "Type Snippet")
        #expect(KeyboardCommands.editSnippetsTitle == "Edit Snippets…")
    }
}

// MARK: - Sending

/// Stands in for the session: records each step as it is asked for.
@MainActor
final class FakeSnippetOutput: SnippetOutput {
    private(set) var events: [String] = []
    /// Text steps fail, as a print request that errors would.
    var failsText = false
    /// Held before a text step with this text returns, when set.
    var holdText: (text: String, latch: Latch)?

    func typeSnippetText(_ text: String, slowly: Bool) async -> Bool {
        events.append(slowly ? "slow text:\(text)" : "text:\(text)")
        if let holdText, holdText.text == text {
            await holdText.latch.wait()
        }
        return !failsText
    }

    func pressSnippetKeys(_ keys: [String]) async -> Bool {
        events.append("keys:" + keys.joined(separator: "+"))
        return true
    }

    func pauseSnippet(seconds: Double) async {
        events.append("wait:\(seconds)")
        try? await Task.sleep(for: .seconds(seconds))
    }
}

@MainActor
@Suite("Snippet runs")
struct SnippetRunnerTests {
    let runner = SnippetRunner()
    let output = FakeSnippetOutput()
    let log = SessionLog(destination: .inMemory())

    @Test func stepsRunInOrderEachAfterTheLast() async {
        let steps: [SnippetStep] = [
            .text("user"),
            .key(code: "Tab", label: "Tab"),
            .chord(modifiers: ["ControlLeft", "AltLeft"], key: "Delete", label: "Ctrl+Alt+Del"),
            .wait(seconds: 0.01),
            .text("done\n"),
        ]
        await runner.enqueue(steps, name: "Sign in", to: output, log: log).value
        #expect(output.events == ["text:user", "keys:Tab", "keys:ControlLeft+AltLeft+Delete", "wait:0.01", "text:done\n"])
        #expect(runner.isIdle)
    }

    /// A snippet that types slowly sends its text slowly; its keys and pauses are as always.
    @Test func aSlowSnippetsTextGoesSlowly() async {
        let steps: [SnippetStep] = [.text("user"), .key(code: "Tab", label: "Tab"), .wait(seconds: 0.01), .text("done")]
        await runner.enqueue(steps, name: "BIOS", typesSlowly: true, to: output, log: log).value
        #expect(output.events == ["slow text:user", "keys:Tab", "wait:0.01", "slow text:done"])
    }

    @Test func aStepThatFailsEndsTheRun() async {
        output.failsText = true
        await runner.enqueue([.text("a"), .key(code: "Enter", label: "Return"), .text("b")], name: "x", to: output, log: log).value
        #expect(output.events == ["text:a"])
    }

    @Test func stopCutsAPauseShortAndSendsNothingAfterIt() async {
        let run = runner.enqueue([.text("a"), .wait(seconds: 30), .text("b")], name: "x", to: output, log: log)
        #expect(await waitUntil { output.events.count == 2 })

        let stoppedAt = ContinuousClock.now
        runner.cancelAll()
        await run.value
        #expect(ContinuousClock.now - stoppedAt < .seconds(5))
        #expect(output.events == ["text:a", "wait:30.0"])
        #expect(runner.isIdle)
    }

    @Test func aSecondSnippetWaitsForTheFirst() async {
        let latch = Latch()
        output.holdText = ("first", latch)
        let first = runner.enqueue([.text("first")], name: "one", to: output, log: log)
        let second = runner.enqueue([.text("second")], name: "two", to: output, log: log)
        #expect(await waitUntil { output.events == ["text:first"] })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(output.events == ["text:first"])

        await latch.open()
        await first.value
        await second.value
        #expect(output.events == ["text:first", "text:second"])
    }

    @Test func stopDropsTheSnippetsQueuedBehind() async {
        let latch = Latch()
        output.holdText = ("first", latch)
        let first = runner.enqueue([.text("first"), .text("more")], name: "one", to: output, log: log)
        let second = runner.enqueue([.text("second")], name: "two", to: output, log: log)
        #expect(await waitUntil { output.events == ["text:first"] })

        runner.cancelAll()
        await latch.open()
        await first.value
        await second.value
        #expect(output.events == ["text:first"])
    }

    @Test func theRunningNameIsReportedThenCleared() async {
        var names: [String?] = []
        runner.onRunning = { names.append($0) }
        let first = runner.enqueue([.text("a")], name: "one", to: output, log: log)
        let second = runner.enqueue([.text("b")], name: "two", to: output, log: log)
        await first.value
        await second.value
        #expect(names == ["one", "two", nil])
    }
}

/// Snippets through an input manager connected to a stubbed device: text goes to `hid/print`.
@MainActor
@Suite("Typing snippets")
struct TypeSnippetTests {
    let scratch = ScratchDefaults()
    let device = StubDevice()
    let input: InputManager

    init() throws {
        input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        // No HID socket: text goes over HTTP, and a key step finds no socket to go out on.
        input.opensHIDSocket = false
        input.snippetKeyHold = .zero
        input.setGLKVMClient(try device.makeClient())
    }

    private var prints: [String] {
        device.requests(to: "/api/hid/print").map(\.bodyText)
    }

    @Test func textIsTypedAsWrittenNotTrimmed() async throws {
        let run = try #require(input.typeSnippet(Snippet(name: "x", text: "  echo hi\n  ", interpretsEscapes: false)))
        await run.value
        #expect(prints == ["  echo hi\n  "])
        #expect(input.typingSnippetName == nil)
    }

    /// "Type slowly" sends each text step with `slow=true`; otherwise `slow` is left out.
    @Test func aSlowSnippetsTextIsPrintedWithSlow() async throws {
        let slow = try #require(input.typeSnippet(Snippet(name: "x", text: "setup", interpretsEscapes: false, typesSlowly: true)))
        await slow.value
        let fast = try #require(input.typeSnippet(Snippet(name: "y", text: "plain", interpretsEscapes: false)))
        await fast.value

        let requests = device.requests(to: "/api/hid/print")
        #expect(requests.map(\.bodyText) == ["setup", "plain"])
        #expect(requests.map { $0.query["slow"] } == ["true", nil])
    }

    /// A KVM set to always type slowly types every snippet slowly.
    @Test func aKVMSetToTypeSlowlyTypesSnippetsSlowly() async throws {
        input.slowTypingPreferences.setAlwaysTypesSlowly(true, deviceID: "saved-a")
        input.setTypingDevice(id: "saved-a", isSaved: true)
        let run = try #require(input.typeSnippet(Snippet(name: "x", text: "hello", interpretsEscapes: false)))
        await run.value
        #expect(device.requests(to: "/api/hid/print").first?.query["slow"] == "true")
    }

    @Test func aKeyThatCannotBeSentEndsTheSnippet() async throws {
        let run = try #require(input.typeSnippet(Snippet(name: "x", text: #"first\{F2}second"#)))
        await run.value
        #expect(prints == ["first"])
    }

    @Test func nothingIsTypedViewOnlyOrDisconnectedOrInvalid() {
        #expect(input.typeSnippet(Snippet(name: "x", text: #"\{Nope}"#)) == nil)
        #expect(input.typeSnippet(Snippet(name: "x")) == nil)
        input.setViewOnly(true)
        #expect(input.typeSnippet(Snippet(name: "x", text: "hello")) == nil)
        input.setViewOnly(false)
        input.setGLKVMClient(nil)
        #expect(input.typeSnippet(Snippet(name: "x", text: "hello")) == nil)
    }

    @Test func stopEndsTheSnippetAndItsText() async throws {
        let latch = Latch()
        device.setHandler { request in
            if request.path == "/api/hid/print" {
                await latch.wait()
            }
            return .ok()
        }
        let run = try #require(input.typeSnippet(Snippet(name: "Long", text: #"one\{wait 1s}two"#)))
        #expect(await waitUntil { input.typingSnippetName == "Long" && prints.count == 1 })

        input.stopPaste()
        await run.value
        #expect(input.typingSnippetName == nil)
        #expect(await waitUntil { device.cancelledRequests.contains { $0.path == "/api/hid/print" } })
        #expect(prints == ["one"])
        await latch.open()
    }
}

// MARK: - Storage

@MainActor
@Suite("Snippet storage")
struct SnippetStorageTests {
    let scratch = ScratchDefaults()
    let secrets = InMemorySnippetSecrets()

    private func storedData() -> String {
        scratch.defaults.data(forKey: "overlook.snippets.v1").map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    @Test func snippetsComeBackAsSaved() {
        let preferences = SnippetPreferences(defaults: scratch.defaults, secrets: secrets)
        #expect(SnippetPreferences.Keys.snippets == "overlook.snippets.v1")
        #expect(preferences.snippets.isEmpty)

        var plain = preferences.add()
        plain.name = "List"
        plain.text = "  ls -la\n"
        plain.interpretsEscapes = false
        preferences.update(plain)
        var secret = preferences.add()
        secret.name = "Root"
        secret.text = #"hunter2\n"#
        secret.isSecret = true
        preferences.update(secret)

        let reloaded = SnippetPreferences(defaults: scratch.defaults, secrets: secrets)
        #expect(reloaded.snippets == [plain, secret])
    }

    @Test func aSecretsTextIsKeptInTheKeychainNotTheDefaults() {
        let preferences = SnippetPreferences(defaults: scratch.defaults, secrets: secrets)
        var secret = preferences.add()
        secret.name = "Root"
        secret.text = "hunter2"
        secret.isSecret = true
        preferences.update(secret)

        #expect(!storedData().contains("hunter2"))
        #expect(storedData().contains("Root"))
        #expect(secrets.texts[secret.id] == "hunter2")

        // No longer secret: the text moves to the defaults and the keychain item goes.
        secret.isSecret = false
        preferences.update(secret)
        #expect(storedData().contains("hunter2"))
        #expect(secrets.texts[secret.id] == nil)
    }

    @Test func removingASecretDeletesItsKeychainItem() {
        let preferences = SnippetPreferences(defaults: scratch.defaults, secrets: secrets)
        var secret = preferences.add()
        secret.text = "hunter2"
        secret.isSecret = true
        preferences.update(secret)
        #expect(secrets.texts[secret.id] == "hunter2")

        preferences.remove(id: secret.id)
        #expect(preferences.snippets.isEmpty)
        #expect(secrets.texts.isEmpty)
        #expect(SnippetPreferences(defaults: scratch.defaults, secrets: secrets).snippets.isEmpty)
    }

    @Test func typeSlowlyIsKept() {
        let preferences = SnippetPreferences(defaults: scratch.defaults, secrets: secrets)
        var snippet = preferences.add()
        #expect(!snippet.typesSlowly)
        snippet.typesSlowly = true
        preferences.update(snippet)
        #expect(SnippetPreferences(defaults: scratch.defaults, secrets: secrets).snippet(id: snippet.id)?.typesSlowly == true)
    }

    /// Snippets stored before "Type slowly" have no such field, and come back with it off.
    @Test func anOlderSnippetTypesAtFullSpeed() throws {
        let id = UUID()
        let old = #"[{"id":"\#(id.uuidString)","name":"Old","text":"ls","interpretsEscapes":true,"isSecret":false}]"#
        scratch.defaults.set(Data(old.utf8), forKey: SnippetPreferences.Keys.snippets)

        let preferences = SnippetPreferences(defaults: scratch.defaults, secrets: secrets)
        let snippet = try #require(preferences.snippet(id: id))
        #expect(snippet.name == "Old")
        #expect(snippet.text == "ls")
        #expect(!snippet.typesSlowly)
    }

    @Test func theAppsListUsesTheTestHostsStores() {
        #expect(SnippetPreferences.shared.defaults === AppEnvironment.defaults)
        #expect(AppEnvironment.makeSnippetSecretStore() is InMemorySnippetSecrets)
    }
}
