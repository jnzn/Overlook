import Foundation
import AppKit
import Combine

// Settings kept on this Mac rather than on the KVM, one object each for every console window and
// for the Settings window (Overlook › Settings…). They used to be read once by each window's own
// `InputManager` and `CaptureManager`, so a change made in one window did not reach the others,
// and nothing could be changed with no window open. Every session is handed these objects now, and
// the Settings window binds to the same ones. The keys are the ones these settings have always been
// stored under. (`AudioPreferences` and `NetworkPreferences` follow the same pattern, in their own
// files.)

// MARK: - Input

/// Relative mouse mode on this Mac (the local sensitivity and whether raw counts are sent), the
/// trackpad scroll speed, and whether macOS's own shortcuts go to the target.
@MainActor
final class InputPreferences: ObservableObject {
    enum Keys {
        static let relativeSensitivity = "overlook.relativeMouseSensitivity"
        static let unacceleratedInput = "overlook.relativeMouseUnacceleratedInput"
        static let trackpadScrollSpeed = "overlook.input.trackpadScrollSpeed"
        static let sendsSystemShortcuts = "overlook.input.sendSystemShortcuts"
        static let remoteKeyboardShortcuts = "overlook.input.remoteKeyboardShortcuts"
    }

    /// The range and step the Settings slider offers.
    static let sensitivityRange: ClosedRange<Double> = 0.25...4.0
    static let sensitivityStep: Double = 0.05

    /// The range and step of the Trackpad scroll speed slider.
    static let trackpadScrollSpeedRange: ClosedRange<Double> = 0.25...4.0
    static let trackpadScrollSpeedStep: Double = 0.25

    /// Multiplier applied to relative mouse movement. With accelerated input it sits on top of the
    /// view-to-remote scale; with unaccelerated input it is the only factor. Read on every captured
    /// mouse move, so a change applies at once in every window.
    @Published var relativeSensitivity: Double {
        didSet { defaults.set(relativeSensitivity, forKey: Keys.relativeSensitivity) }
    }

    /// Send the mouse's raw movement counts (kCGEventUnacceleratedPointerMovementX/Y) instead of
    /// macOS-accelerated deltas, so the target applies its own pointer settings once.
    @Published var useUnacceleratedRelativeInput: Bool {
        didSet { defaults.set(useUnacceleratedRelativeInput, forKey: Keys.unacceleratedInput) }
    }

    /// How fast a trackpad or Magic Mouse scrolls the target: at 1× a wheel step goes out for
    /// every 10 points scrolled, at 2× for every 5 (`ScrollAccumulator.stepSize(speed:)`). A
    /// notched wheel is not affected. Read on every scroll event, so a change applies at once in
    /// every window.
    @Published var trackpadScrollSpeed: Double {
        didSet { defaults.set(trackpadScrollSpeed, forKey: Keys.trackpadScrollSpeed) }
    }

    /// While keys are going to the target, ⌘Tab, ⌘Space, Mission Control, ⇧⌘3/4/5 and macOS's
    /// other shortcuts go there too, through an event tap (`SystemShortcutTap`), which needs
    /// Accessibility access. Off unless turned on.
    @Published var sendsSystemShortcuts: Bool {
        didSet { defaults.set(sendsSystemShortcuts, forKey: Keys.sendsSystemShortcuts) }
    }

    /// The operator's shortcuts for Insert, Ctrl+Alt+Delete and paste while keys are going to
    /// the target (`RemoteKeyboardShortcuts`). None unless recorded. Read on every key, so a
    /// change applies at once in every window. Stored as a string, empty for none, so clearing
    /// them syncs too.
    @Published var remoteKeyboardShortcuts: RemoteKeyboardShortcuts {
        didSet { defaults.set(remoteKeyboardShortcuts.storedString, forKey: Keys.remoteKeyboardShortcuts) }
    }

    /// The app's, on this Mac's own defaults (the test host's suite when hosting the tests).
    static let shared = InputPreferences(defaults: AppEnvironment.defaults)

    /// The app's object for the app's defaults, or one of its own for a test's scratch suite.
    static func forDefaults(_ defaults: UserDefaults) -> InputPreferences {
        defaults === AppEnvironment.defaults ? .shared : InputPreferences(defaults: defaults)
    }

    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        relativeSensitivity = (defaults.object(forKey: Keys.relativeSensitivity) as? Double) ?? 1.0
        useUnacceleratedRelativeInput = defaults.bool(forKey: Keys.unacceleratedInput)
        let speed = (defaults.object(forKey: Keys.trackpadScrollSpeed) as? Double) ?? 1.0
        trackpadScrollSpeed = min(max(speed, Self.trackpadScrollSpeedRange.lowerBound), Self.trackpadScrollSpeedRange.upperBound)
        sendsSystemShortcuts = defaults.bool(forKey: Keys.sendsSystemShortcuts)
        remoteKeyboardShortcuts = RemoteKeyboardShortcuts(storedString: defaults.string(forKey: Keys.remoteKeyboardShortcuts))
    }
}

// MARK: - Capture

/// Screenshots and recordings: what a recording keeps, its codec, where files go, and whether the
/// capture region's outline is drawn. The region itself is not here: it belongs to the window it was
/// drawn in and is never saved (`CaptureManager.captureRegion`).
@MainActor
final class CapturePreferences: ObservableObject {
    enum Keys {
        static let recordingMode = "overlook.capture.recordingMode"
        static let videoCodec = "overlook.capture.videoCodec"
        static let showsRegionOutline = "overlook.capture.showsRegionOutline"
        static var screenshotsFolder: String { CaptureManager.Folder.screenshots.defaultsKey }
        static var recordingsFolder: String { CaptureManager.Folder.recordings.defaultsKey }
    }

    @Published var recordingMode: RecordingMode {
        didSet { defaults.set(recordingMode.rawValue, forKey: Keys.recordingMode) }
    }
    @Published var videoCodec: RecordingVideoCodec {
        didSet { defaults.set(videoCodec.rawValue, forKey: Keys.videoCodec) }
    }
    @Published var screenshotsFolder: URL {
        didSet { defaults.set(screenshotsFolder.path, forKey: Keys.screenshotsFolder) }
    }
    @Published var recordingsFolder: URL {
        didSet { defaults.set(recordingsFolder.path, forKey: Keys.recordingsFolder) }
    }
    /// Whether the dashed outline of a set region is drawn over the video. Off hides the outline
    /// only; the region stays in effect.
    @Published var showsRegionOutline: Bool {
        didSet { defaults.set(showsRegionOutline, forKey: Keys.showsRegionOutline) }
    }

    /// The app's, on this Mac's own defaults (the test host's suite when hosting the tests).
    static let shared = CapturePreferences(defaults: AppEnvironment.defaults)

    /// The app's object for the app's defaults, or one of its own for a test's scratch suite.
    static func forDefaults(_ defaults: UserDefaults) -> CapturePreferences {
        defaults === AppEnvironment.defaults ? .shared : CapturePreferences(defaults: defaults)
    }

    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        recordingMode = RecordingMode(rawValue: defaults.string(forKey: Keys.recordingMode) ?? "") ?? .videoAndAudio
        videoCodec = RecordingVideoCodec(rawValue: defaults.string(forKey: Keys.videoCodec) ?? "") ?? .h264
        screenshotsFolder = Self.storedFolder(.screenshots, in: defaults)
        recordingsFolder = Self.storedFolder(.recordings, in: defaults)
        showsRegionOutline = defaults.object(forKey: Keys.showsRegionOutline) as? Bool ?? true
    }

    func folderURL(_ folder: CaptureManager.Folder) -> URL {
        switch folder {
        case .screenshots: return screenshotsFolder
        case .recordings: return recordingsFolder
        }
    }

    func setFolder(_ folder: CaptureManager.Folder, to url: URL) {
        switch folder {
        case .screenshots: screenshotsFolder = url
        case .recordings: recordingsFolder = url
        }
    }

    func resetFolder(_ folder: CaptureManager.Folder) {
        setFolder(folder, to: folder.defaultURL)
    }

    /// Asks for a folder with an open panel and keeps it. Needs no window: the panel is app-modal.
    func chooseFolder(_ folder: CaptureManager.Folder) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where Overlook saves \(folder.title.lowercased())."
        panel.directoryURL = folderURL(folder)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setFolder(folder, to: url)
    }

    /// Opens the folder in Finder, making it first if nothing has been saved there yet.
    func revealFolder(_ folder: CaptureManager.Folder) {
        let url = folderURL(folder)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    private static func storedFolder(_ folder: CaptureManager.Folder, in defaults: UserDefaults) -> URL {
        if let path = defaults.string(forKey: folder.defaultsKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return folder.defaultURL
    }
}

// MARK: - Connecting

/// What Overlook does as it connects.
@MainActor
final class ConnectionPreferences: ObservableObject {
    enum Keys {
        static let wakeDisplayOnConnect = "overlook.connection.wakeDisplayOnConnect"
    }

    /// Send one Shift tap (ShiftLeft down, then up) through the HID socket each time it comes up,
    /// so a target whose display has gone to sleep shows something. Off unless turned on.
    @Published var wakeDisplayOnConnect: Bool {
        didSet { defaults.set(wakeDisplayOnConnect, forKey: Keys.wakeDisplayOnConnect) }
    }

    /// The app's, on this Mac's own defaults (the test host's suite when hosting the tests).
    static let shared = ConnectionPreferences(defaults: AppEnvironment.defaults)

    /// The app's object for the app's defaults, or one of its own for a test's scratch suite.
    static func forDefaults(_ defaults: UserDefaults) -> ConnectionPreferences {
        defaults === AppEnvironment.defaults ? .shared : ConnectionPreferences(defaults: defaults)
    }

    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        wakeDisplayOnConnect = defaults.bool(forKey: Keys.wakeDisplayOnConnect)
    }
}

// MARK: - Display

/// How console windows use this Mac's display.
@MainActor
final class DisplayPreferences: ObservableObject {
    enum Keys {
        static let alwaysFullScreen = "overlook.display.alwaysFullScreen"
        static let nativePixelsInFullScreen = "overlook.display.nativePixelsInFullScreen"
        static let offersRefit = "overlook.display.offersRefit"
    }

    /// Every console window goes into macOS full screen as it opens. Off unless turned on.
    @Published var alwaysFullScreen: Bool {
        didSet { defaults.set(alwaysFullScreen, forKey: Keys.alwaysFullScreen) }
    }

    /// While Overlook is in front in full screen, its display runs at exactly twice the panel's
    /// size in points, so a Pixels – Sharp stream lands on the panel 1:1 (`NativeDisplayMode`).
    /// Off unless turned on.
    @Published var nativePixelsInFullScreen: Bool {
        didSet { defaults.set(nativePixelsInFullScreen, forKey: Keys.nativePixelsInFullScreen) }
    }

    /// After a connect, a KVM whose EDID Overlook fitted for another screen gets the "Fitted for
    /// another screen" offer to refit it for this Mac (`RefitOffer`). Off unless turned on.
    @Published var offersRefit: Bool {
        didSet { defaults.set(offersRefit, forKey: Keys.offersRefit) }
    }

    static let shared = DisplayPreferences(defaults: AppEnvironment.defaults)

    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        alwaysFullScreen = defaults.bool(forKey: Keys.alwaysFullScreen)
        nativePixelsInFullScreen = defaults.bool(forKey: Keys.nativePixelsInFullScreen)
        offersRefit = defaults.bool(forKey: Keys.offersRefit)
    }
}

// MARK: - Snippets

/// Keyboard › Type Snippet's snippets: one list for every KVM, in Settings › Snippets' order. The
/// list is stored under `overlook.snippets.v1`; a secret snippet's text is not, it is kept in the
/// keychain (`SnippetSecretStore`) under the snippet's id.
@MainActor
final class SnippetPreferences: ObservableObject {
    enum Keys {
        static let snippets = "overlook.snippets.v1"
    }

    /// A snippet as stored in the defaults: a secret one without its text. `typesSlowly` came
    /// later, so a snippet stored before it has none, which reads as off.
    private struct Record: Codable {
        var id: UUID
        var name: String
        var text: String?
        var interpretsEscapes: Bool
        var isSecret: Bool
        var typesSlowly: Bool?
    }

    @Published private(set) var snippets: [Snippet]

    /// The app's, on this Mac's own defaults and keychain (the test host's suite and a store in
    /// memory when hosting the tests).
    static let shared = SnippetPreferences(defaults: AppEnvironment.defaults, secrets: AppEnvironment.makeSnippetSecretStore())

    let defaults: UserDefaults
    private let secrets: SnippetSecretStore

    init(defaults: UserDefaults, secrets: SnippetSecretStore) {
        self.defaults = defaults
        self.secrets = secrets
        let records = defaults.data(forKey: Keys.snippets)
            .flatMap { try? JSONDecoder().decode([Record].self, from: $0) } ?? []
        snippets = records.map { record in
            Snippet(
                id: record.id,
                name: record.name,
                text: record.isSecret ? (secrets.text(for: record.id) ?? "") : (record.text ?? ""),
                interpretsEscapes: record.interpretsEscapes,
                isSecret: record.isSecret,
                typesSlowly: record.typesSlowly ?? false
            )
        }
    }

    func snippet(id: UUID) -> Snippet? {
        snippets.first { $0.id == id }
    }

    /// Adds an empty snippet at the end of the list and returns it.
    @discardableResult
    func add() -> Snippet {
        let snippet = Snippet(name: "New Snippet")
        snippets.append(snippet)
        save()
        return snippet
    }

    /// Replaces the snippet with the same id. A secret one's text goes to the keychain before the
    /// list is saved without it; one that stops being secret has its text saved in the list before
    /// the keychain item goes.
    func update(_ snippet: Snippet) {
        guard let index = snippets.firstIndex(where: { $0.id == snippet.id }) else { return }
        let old = snippets[index]
        guard old != snippet else { return }
        if snippet.isSecret, !old.isSecret || old.text != snippet.text {
            secrets.setText(snippet.text, for: snippet.id)
        }
        snippets[index] = snippet
        save()
        if old.isSecret, !snippet.isSecret {
            secrets.deleteText(for: snippet.id)
        }
    }

    func remove(id: UUID) {
        guard let index = snippets.firstIndex(where: { $0.id == id }) else { return }
        let removed = snippets.remove(at: index)
        save()
        if removed.isSecret {
            secrets.deleteText(for: removed.id)
        }
    }

    private func save() {
        let records = snippets.map { snippet in
            Record(
                id: snippet.id,
                name: snippet.name,
                text: snippet.isSecret ? nil : snippet.text,
                interpretsEscapes: snippet.interpretsEscapes,
                isSecret: snippet.isSecret,
                typesSlowly: snippet.typesSlowly
            )
        }
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: Keys.snippets)
    }
}

// Sync between Macs (`SettingsSync`) reads and replaces the list a snippet at a time, each in the
// form the list stores it (`Record`, as JSON), so a field added to a snippet later syncs with
// nothing to change here. A secret snippet's text is never part of it.
extension SnippetPreferences {
    /// The field Sync between Macs adds to each snippet's record: its place in the list, from 0,
    /// so the list keeps its order on every Mac. Not stored in the list itself.
    static let syncPositionField = "position"

    /// Each snippet as the list stores it, with its id (`UUID.uuidString`) and its place in the
    /// list (`syncPositionField`): a secret one without its text.
    func syncedSnippetRecords() -> [(id: String, value: JSONValue)] {
        let records = defaults.data(forKey: Keys.snippets)
            .flatMap { try? JSONDecoder().decode([Record].self, from: $0) } ?? []
        return records.enumerated().compactMap { position, record in
            var stored = record
            if stored.isSecret {
                stored.text = nil
            }
            guard case .object(var fields)? = Self.syncValue(of: stored) else { return nil }
            fields[Self.syncPositionField] = .int(position)
            return (id: record.id.uuidString, value: .object(fields))
        }
    }

    /// Sync between Macs: makes the list `records`, in that order, and removes the snippets
    /// `removedIDs` names. A record this build can't read leaves its snippet as it is, and a
    /// snippet neither listed nor removed stays, after the others. The keychain follows: a secret
    /// snippet that goes, or stops being secret, loses its keychain item; one that becomes secret
    /// keeps the text it had on this Mac, moved to the keychain, as the other Mac's text never
    /// travels.
    func applySyncedSnippetRecords(_ records: [(id: String, value: JSONValue)], removing removedIDs: Set<String>) {
        let current = defaults.data(forKey: Keys.snippets)
            .flatMap { try? JSONDecoder().decode([Record].self, from: $0) } ?? []
        let removing = Set(removedIDs.compactMap(UUID.init(uuidString:)))
        var incoming: [UUID: Record] = [:]
        var order: [UUID] = []
        for (id, value) in records {
            guard let uuid = UUID(uuidString: id), !removing.contains(uuid), incoming[uuid] == nil,
                  let data = try? JSONEncoder().encode(value),
                  var record = try? JSONDecoder().decode(Record.self, from: data),
                  record.id == uuid else { continue }
            if record.isSecret {
                record.text = nil
            }
            incoming[uuid] = record
            order.append(uuid)
        }

        var unlisted = current.filter { !removing.contains($0.id) }
        var updated: [Record] = []
        for id in order {
            if let record = incoming[id] {
                updated.append(record)
                unlisted.removeAll { $0.id == id }
            }
        }
        // Snippets not listed, or listed in a form this build can't read, stay, after the rest.
        updated += unlisted
        guard updated.map({ Self.syncValue(of: $0) }) != current.map({ Self.syncValue(of: $0) }),
              let data = try? JSONEncoder().encode(updated) else { return }

        for old in current {
            let new = updated.first { $0.id == old.id }
            if old.isSecret, new?.isSecret != true {
                secrets.deleteText(for: old.id)
            } else if !old.isSecret, new?.isSecret == true, let text = old.text, !text.isEmpty,
                      secrets.text(for: old.id) == nil {
                secrets.setText(text, for: old.id)
            }
        }
        defaults.set(data, forKey: Keys.snippets)
        // Read back as launch reads the list, secret texts from the keychain included.
        snippets = SnippetPreferences(defaults: defaults, secrets: secrets).snippets
    }

    /// A stored snippet as JSON. Generic so it can take `Record`, which is private to the class.
    private static func syncValue<Stored: Encodable>(of record: Stored) -> JSONValue? {
        guard let data = try? JSONEncoder().encode(record),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return value.syncNormalized
    }
}

// MARK: - Appearance

/// Light, dark, or following the system, for every Overlook window. Stored under
/// `overlook.appAppearance` with `@AppStorage`, as it always has been.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let key = "overlook.appAppearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// Applies a stored value to the whole app; anything unrecognised follows the system.
    @MainActor
    static func apply(_ stored: String) {
        switch AppAppearance(rawValue: stored) ?? .system {
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .system: NSApp.appearance = nil
        }
    }
}
