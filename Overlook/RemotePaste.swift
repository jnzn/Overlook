import Foundation

/// Types pasted text into the target through the device's `hid/print`, one paste at a time.
///
/// What the endpoint does shapes this:
/// - It cuts the text to `limit` code points, 1024 unless told otherwise. `hidPrint` sends
///   `limit=0`, which turns that off.
/// - It answers only once the device has typed the text, a few milliseconds per key event, and
///   it stops typing when the request's connection closes. A long paste sent as one request
///   would need a timeout of many minutes, so it is split into parts of at most
///   `maxScalarsPerPart` code points, each a request of its own over the client's long-timeout
///   session. A request that does time out then costs one part, not the rest of the paste.
/// - Parts never split a character (`Character`, a grapheme cluster): an emoji sequence, a letter
///   with its combining marks, or a CRLF line end stays whole.
///
/// Pastes run one after another, and the parts of each in order, so two quick ⇧⌘Vs cannot
/// interleave on the target. `cancelAll` stops them: the request under way is cancelled, which
/// closes its connection and so stops the device typing, and no later part is sent.
///
/// A slow paste (`slow`: Paste Slowly, a snippet or a KVM set to type slowly) sends `slow=true`,
/// which has kvmd wait longer between key events, for BIOS and boot screens that drop keys
/// typed at full speed. Otherwise the parameter is left out, and kvmd types at its usual speed.
@MainActor
final class RemotePasteQueue {
    /// kvmd waits 5 ms before each key event and a character takes two or more events, so a part
    /// this size is seconds of typing: well inside `GLKVMClient.printRequestTimeout`, and large
    /// enough that a long paste is not slowed by a request per handful of characters.
    nonisolated static let maxScalarsPerPart = 512
    /// A slow paste's parts are smaller, so each one's typing at the slow pace stays well inside
    /// the request's timeout too.
    nonisolated static let maxScalarsPerSlowPart = 128

    /// How far the paste being typed has got: shown in the window with a Stop button.
    struct Progress: Equatable {
        let characterCount: Int
        let partCount: Int
        var partsDone: Int
        /// The most code points one of its parts holds, for the "Pasting 512 of …" count.
        var scalarsPerPart = RemotePasteQueue.maxScalarsPerPart
    }

    private var tail: Task<Bool, Never>?
    private var pastes: [UUID: Task<Bool, Never>] = [:]
    /// Told when a paste starts, after each part, and when it ends or is stopped (nil).
    var onProgress: ((Progress?) -> Void)?

    /// True when no paste is queued or under way.
    var isIdle: Bool { pastes.isEmpty }

    /// Queues `text` to be typed after any paste already queued, and after `after` when given (the
    /// HID command that lets go of ⇧ on the target). Returns the paste's task, which ends when the
    /// paste is done, has failed, or was stopped, after `onEnd` has been told which.
    @discardableResult
    func enqueue(
        _ text: String,
        to client: GLKVMClient,
        log: SessionLog,
        after: Task<Void, Never>? = nil,
        slow: Bool = false,
        onEnd: ((JobOutcome) -> Void)? = nil
    ) -> Task<Void, Never> {
        let typing = enqueueTyping(text, to: client, log: log, after: after, slow: slow, onEnd: onEnd)
        return Task { _ = await typing.value }
    }

    /// The same, with a task that says whether all of the text was typed: false when it failed or
    /// was stopped. A snippet's text goes this way, so its next step waits for the text and a
    /// failure ends the snippet.
    func enqueueTyping(
        _ text: String,
        to client: GLKVMClient,
        log: SessionLog,
        after: Task<Void, Never>? = nil,
        slow: Bool = false,
        onEnd: ((JobOutcome) -> Void)? = nil
    ) -> Task<Bool, Never> {
        let parts = Self.parts(of: text, maxScalars: Self.scalarsPerPart(slow: slow))
        let characterCount = text.count
        let previous = tail
        let id = UUID()
        let task = Task<Bool, Never> { [weak self] in
            _ = await previous?.value
            await after?.value
            let outcome = await Self.type(parts, characterCount: characterCount, slow: slow, to: client, log: log) { progress in
                self?.onProgress?(progress)
            }
            self?.pastes[id] = nil
            if self?.pastes.isEmpty == true {
                self?.onProgress?(nil)
            }
            onEnd?(outcome)
            return outcome == .finished
        }
        pastes[id] = task
        tail = task
        return task
    }

    /// Stops every queued paste and the one under way.
    func cancelAll() {
        for task in pastes.values {
            task.cancel()
        }
        pastes.removeAll()
        tail = nil
        onProgress?(nil)
    }

    /// Types the parts in order: finished when every one was typed, stopped when the paste was
    /// cancelled, failed with the device's error otherwise.
    private static func type(
        _ parts: [String],
        characterCount: Int,
        slow: Bool,
        to client: GLKVMClient,
        log: SessionLog,
        report: (Progress) -> Void
    ) async -> JobOutcome {
        guard !Task.isCancelled else { return .stopped }
        var progress = Progress(characterCount: characterCount, partCount: parts.count, partsDone: 0, scalarsPerPart: Self.scalarsPerPart(slow: slow))
        report(progress)
        let keymap = try? await client.getSystemConfig().keymap
        let pace = slow ? " slowly" : ""
        log.info(.hid, parts.count > 1
            ? "Pasting \(characterCount) characters\(pace) in \(parts.count) parts"
            : "Pasting \(characterCount) characters\(pace)")
        for (index, part) in parts.enumerated() {
            guard !Task.isCancelled else {
                log.notice(.hid, "Paste stopped after part \(index) of \(parts.count)")
                return .stopped
            }
            do {
                // `slow` is sent only when wanted, so an ordinary paste's request is as it was.
                try await client.hidPrint(text: part, keymap: keymap, slow: slow ? true : nil)
                progress.partsDone = index + 1
                report(progress)
            } catch {
                if Task.isCancelled {
                    log.notice(.hid, "Paste stopped during part \(index + 1) of \(parts.count)")
                    return .stopped
                }
                log.warning(.hid, "Paste to remote failed at part \(index + 1) of \(parts.count): \(error.localizedDescription)")
                return .failed(error.localizedDescription)
            }
        }
        return .finished
    }

    /// The size of a paste's parts: smaller for a slow one.
    nonisolated static func scalarsPerPart(slow: Bool) -> Int {
        slow ? maxScalarsPerSlowPart : maxScalarsPerPart
    }

    /// Splits `text` into parts of at most `maxScalars` code points (kvmd counts code points),
    /// breaking only between characters. A single character longer than that is a part of its own.
    nonisolated static func parts(of text: String, maxScalars: Int = maxScalarsPerPart) -> [String] {
        var parts: [String] = []
        var current = ""
        var currentScalars = 0
        for character in text {
            let scalars = character.unicodeScalars.count
            if currentScalars > 0, currentScalars + scalars > maxScalars {
                parts.append(current)
                current = ""
                currentScalars = 0
            }
            current.append(character)
            currentScalars += scalars
        }
        if !current.isEmpty {
            parts.append(current)
        }
        return parts
    }
}

// MARK: - Typing slowly

/// Whether a paste or a snippet's text is typed slowly (`slow=true` on `hid/print`): when the
/// paste is Edit › Paste Slowly to Target, the snippet has "Type slowly" on, or the KVM is set to
/// "Always type slowly to this KVM". Any one of them is enough.
enum TypingPace {
    static func isSlow(pastesSlowly: Bool = false, snippetTypesSlowly: Bool = false, kvmAlwaysTypesSlowly: Bool) -> Bool {
        pastesSlowly || snippetTypesSlowly || kvmAlwaysTypesSlowly
    }
}

/// The saved KVMs set to "Always type slowly to this KVM" (the Connections panel's Edit… sheet),
/// on this Mac, in `AppEnvironment.defaults`: a dictionary from the saved device's id
/// (`KVMDevice.id`, "saved-…") to "on", the way the boot key and the wake target are kept per
/// device, so sync between Macs carries it like them (`SyncedSetting.perKVMKeys`).
@MainActor
final class SlowTypingPreferences {
    nonisolated static let defaultsKey = "overlook.slow_typing.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    nonisolated static let onValue = "on"

    private var choices: [String: String] {
        (defaults.dictionary(forKey: Self.defaultsKey) as? [String: String]) ?? [:]
    }

    /// Whether every paste and snippet to the device `deviceID` is typed slowly. Off until set.
    func alwaysTypesSlowly(deviceID: String) -> Bool {
        choices[deviceID] == Self.onValue
    }

    func setAlwaysTypesSlowly(_ slowly: Bool, deviceID: String) {
        var choices = choices
        guard (choices[deviceID] == Self.onValue) != slowly else { return }
        choices[deviceID] = slowly ? Self.onValue : nil
        defaults.set(choices, forKey: Self.defaultsKey)
    }
}
