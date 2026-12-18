import SwiftUI
import AppKit
import Combine
import Carbon.HIToolbox

// Overlook › Settings… (⌘,): the settings kept on this Mac, in a standard macOS Settings window
// with toolbar tabs. The console's Settings panel keeps only what is stored on the KVM itself, and
// links here. Every control binds to the app's shared settings object for its area (`.shared`),
// stored under the key that setting has always had, so it works with no console window open and a
// change applies to every window.

// MARK: - Tabs

/// The Settings window's tabs, in toolbar order.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case audio
    case capture
    case input
    case snippets
    case network

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .audio: return "Audio"
        case .capture: return "Capture"
        case .input: return "Input"
        case .snippets: return "Snippets"
        case .network: return "Network"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .audio: return "speaker.wave.2"
        case .capture: return "camera"
        case .input: return "computermouse"
        case .snippets: return "text.append"
        case .network: return "network"
        }
    }

    /// The keys the tab's controls read and write, in the order the controls appear.
    var storedKeys: [String] {
        switch self {
        case .general:
            return [AppAppearance.key, ConnectionPreferences.Keys.wakeDisplayOnConnect]
                + NotificationPreferences.Keys.all
                + [SettingsSync.Keys.enabled]
        case .audio:
            return [
                AudioPreferences.Keys.audioEnabled,
                AudioPreferences.Keys.playbackScope,
                AudioPreferences.Keys.micEnabled,
                AudioPreferences.Keys.inputDeviceUID,
                AudioPreferences.Keys.outputDeviceUID,
            ]
        case .capture:
            return [
                CapturePreferences.Keys.recordingMode,
                CapturePreferences.Keys.videoCodec,
                CapturePreferences.Keys.screenshotsFolder,
                CapturePreferences.Keys.recordingsFolder,
                CapturePreferences.Keys.showsRegionOutline,
            ]
        case .input:
            return [
                InputPreferences.Keys.relativeSensitivity,
                InputPreferences.Keys.unacceleratedInput,
                InputPreferences.Keys.trackpadScrollSpeed,
                InputPreferences.Keys.sendsSystemShortcuts,
                InputPreferences.Keys.remoteKeyboardShortcuts,
            ]
        case .snippets:
            return [SnippetPreferences.Keys.snippets]
        case .network:
            return [NetworkPreferences.Keys.mediaAddresses]
        }
    }
}

/// Which tab the Settings window shows. One for the app, so a menu item can open the window on
/// the tab it is about (Keyboard › Type Snippet › Edit Snippets…).
@MainActor
final class SettingsTabSelection: ObservableObject {
    static let shared = SettingsTabSelection()

    @Published var tab: SettingsTab = .general
}

// MARK: - What the open windows are doing

/// What the Settings window needs to know about the console windows: whether any is connected,
/// which "Video and audio addresses" choice each connected one was made with, and whether macOS
/// refused one the microphone. Follows the registry's sessions as windows open and close.
@MainActor
final class SettingsSessionsModel: ObservableObject {
    @Published private(set) var connectedCount = 0
    /// The "Video and audio addresses" choice each connected window connected with.
    @Published private(set) var mediaAddressesInEffect: [MediaAddresses] = []
    @Published private(set) var isMicrophoneAccessDenied = false

    private weak var registry: SessionRegistry?
    private var registryWatch: AnyCancellable?
    private var sessionWatch: AnyCancellable?

    init(registry: SessionRegistry?) {
        self.registry = registry
        // `@Published` fires before the value changes; read the registry back a turn later.
        registryWatch = registry?.$sessions
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.watchSessions() }
        refresh()
    }

    private func watchSessions() {
        let sessions = registry?.sessions ?? []
        let changes: [AnyPublisher<Void, Never>] = sessions.flatMap { session in
            [
                session.connection.$connectedDevice.map { _ in () }.eraseToAnyPublisher(),
                session.webRTCManager.$mediaAddressesInEffect.map { _ in () }.eraseToAnyPublisher(),
                session.webRTCManager.$isMicrophoneAccessDenied.map { _ in () }.eraseToAnyPublisher(),
            ]
        }
        sessionWatch = Publishers.MergeMany(changes)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.refresh() }
        refresh()
    }

    func refresh() {
        let sessions = registry?.sessions ?? []
        let connected = sessions.filter { $0.connection.connectedDevice != nil }
        connectedCount = connected.count
        mediaAddressesInEffect = connected.compactMap { $0.webRTCManager.mediaAddressesInEffect }
        isMicrophoneAccessDenied = sessions.contains { $0.webRTCManager.isMicrophoneAccessDenied }
    }

    /// Reconnects the stream of every connected window, so new audio settings take effect.
    func reconnectConnectedWindows() async {
        for session in registry?.sessions ?? [] {
            guard let device = session.connection.connectedDevice else { continue }
            await session.webRTCManager.reconnect(to: device, reason: "Audio settings changed")
        }
    }
}

// MARK: - The window

struct OverlookSettingsView: View {
    let audio: AudioPreferences
    let capture: CapturePreferences
    let input: InputPreferences
    let network: NetworkPreferences
    let connection: ConnectionPreferences
    let snippets: SnippetPreferences
    let notifications: NotificationPreferences
    /// Sync between Macs; nil while the app hosts the tests, which never sync.
    let sync: SettingsSync?
    @StateObject private var sessions: SettingsSessionsModel
    @StateObject private var paneHeights = SettingsPaneHeights()

    @ObservedObject private var selection = SettingsTabSelection.shared

    /// The app's shared settings objects unless a caller hands others.
    init(
        registry: SessionRegistry?,
        audio: AudioPreferences? = nil,
        capture: CapturePreferences? = nil,
        input: InputPreferences? = nil,
        network: NetworkPreferences? = nil,
        connection: ConnectionPreferences? = nil,
        snippets: SnippetPreferences? = nil,
        notifications: NotificationPreferences? = nil,
        sync: SettingsSync? = nil
    ) {
        self.audio = audio ?? .shared
        self.capture = capture ?? .shared
        self.input = input ?? .shared
        self.network = network ?? .shared
        self.connection = connection ?? .shared
        self.snippets = snippets ?? .shared
        self.notifications = notifications ?? .shared
        self.sync = sync
        _sessions = StateObject(wrappedValue: SettingsSessionsModel(registry: registry))
    }

    var body: some View {
        TabView(selection: $selection.tab) {
            ForEach(SettingsTab.allCases) { tab in
                pane(for: tab)
                    .tabItem { Label(tab.title, systemImage: tab.systemImage) }
                    .tag(tab)
            }
        }
        .environmentObject(paneHeights)
    }

    @ViewBuilder
    private func pane(for tab: SettingsTab) -> some View {
        switch tab {
        case .general:
            GeneralSettingsPane(connection: connection, notifications: notifications, sync: sync)
        case .audio:
            AudioSettingsPane(preferences: audio, sessions: sessions)
        case .capture:
            CaptureSettingsPane(preferences: capture)
        case .input:
            InputSettingsPane(preferences: input)
        case .snippets:
            SnippetsSettingsPane(preferences: snippets)
        case .network:
            NetworkSettingsPane(preferences: network, sessions: sessions)
        }
    }
}

/// How tall each tab's form is, as measured while the window is open, so a tab comes back at its
/// own height when it's chosen again.
@MainActor
final class SettingsPaneHeights: ObservableObject {
    @Published private(set) var heights: [SettingsTab: CGFloat] = [:]

    /// A shrink smaller than this is ignored. While the window resizes, a grouped form's content
    /// height moves by a few points as the toolbar's inset comes and goes; following those would
    /// resize the window again, and again. Rows and captions that come and go are taller than this.
    static let shrinkThreshold: CGFloat = 12

    /// The height a pane takes after measuring `contentHeight`, given the height it has now, or
    /// nil to keep the one it has: it grows at once, and shrinks only past `shrinkThreshold`.
    static func height(afterMeasuring contentHeight: CGFloat, current: CGFloat?) -> CGFloat? {
        guard contentHeight > 0 else { return nil }
        let measured = contentHeight.rounded(.up)
        guard let current else { return measured }
        if measured > current || measured < current - shrinkThreshold {
            return measured
        }
        return nil
    }

    func record(contentHeight: CGFloat, for tab: SettingsTab) {
        if let height = Self.height(afterMeasuring: contentHeight, current: heights[tab]) {
            heights[tab] = height
        }
    }
}

/// One tab's content: a grouped form of a fixed width, as macOS's own Settings windows have, as
/// tall as its rows, so it doesn't scroll. On macOS 15 and later the form's content is measured,
/// so the pane follows rows and captions that come and go, long device names and the text size.
/// macOS 14 can't measure it; there the pane takes `fallbackHeight`, which is also its height
/// until the first measurement arrives. Each tab's fallback is what it measured on a current
/// macOS at the default text size in its tallest state, plus some room; macOS 14's rows are
/// shorter.
private struct SettingsPane<Content: View>: View {
    let tab: SettingsTab
    let fallbackHeight: CGFloat
    @ViewBuilder let content: Content

    @EnvironmentObject private var heights: SettingsPaneHeights

    var body: some View {
        if #available(macOS 15, *) {
            form
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    // The content alone: the top inset is the toolbar, which the form runs
                    // under, and isn't part of the pane's frame.
                    geometry.contentSize.height
                } action: { _, contentHeight in
                    heights.record(contentHeight: contentHeight, for: tab)
                }
                .frame(width: 520, height: heights.heights[tab] ?? fallbackHeight)
        } else {
            form
                .frame(width: 520, height: fallbackHeight)
        }
    }

    private var form: some View {
        Form {
            content
        }
        .formStyle(.grouped)
    }
}

/// Grey explanatory text under a control.
struct SettingsCaption: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - General

private struct GeneralSettingsPane: View {
    @ObservedObject var connection: ConnectionPreferences
    @ObservedObject var display: DisplayPreferences = .shared
    let notifications: NotificationPreferences
    let sync: SettingsSync?
    @AppStorage(AppAppearance.key) private var appAppearance: String = AppAppearance.system.rawValue

    var body: some View {
        SettingsPane(tab: .general, fallbackHeight: sync == nil ? 590 : 850) {
            Section {
                Picker("App appearance", selection: $appAppearance) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.title).tag(appearance.rawValue)
                    }
                }
                .onChange(of: appAppearance) { _, newValue in
                    // Console windows apply it too; this covers having none open.
                    AppAppearance.apply(newValue)
                }
            }

            Section {
                Toggle("Wake the target's display when connecting", isOn: $connection.wakeDisplayOnConnect)
                    .help("After each connect, and each automatic reconnect of the keyboard and mouse link, Overlook presses and releases Shift on the target once. Not sent when Keyboard Control is off on the device.")
            } footer: {
                SettingsCaption("Sends one Shift key press after each connect. Off by default.")
            }

            Section {
                Toggle("Always open in full screen", isOn: $display.alwaysFullScreen)
                    .help("Each console window goes into macOS full screen as it opens.")
                Toggle("Native pixels in full screen", isOn: $display.nativePixelsInFullScreen)
                    .help("While Overlook is in front in full screen, this Mac's display switches to the mode drawn at exactly the panel's own pixels (on a 13-inch MacBook Air: looks like 1280×832). Your own display setting comes back as soon as you leave full screen, switch apps or quit. The screen blanks for a moment on each switch.")
                Toggle("Offer to refit the EDID for this Mac", isOn: $display.offersRefit)
                    .help("After connecting to a KVM whose EDID Overlook fitted for another screen, show \"Fitted for another screen\" with a Refit for this Mac button.")
            } footer: {
                SettingsCaption("Native pixels pairs with Fit this Mac › Full screen in Pixels – Sharp: one Windows pixel per screen pixel, nothing rescaled.")
            }

            ConnectionProfilesSettingsSection(preferences: ConnectionProfilePreferences.shared)

            NotificationsSettingsSection(preferences: notifications)
            if let sync {
                SyncSettingsSection(sync: sync)
            }
        }
    }
}

/// Settings › General › Notifications: Send notifications, the line saying macOS blocks them when
/// it does, and one switch per event, greyed out while Send notifications is off.
private struct NotificationsSettingsSection: View {
    @ObservedObject var preferences: NotificationPreferences
    @StateObject private var permission = NotificationPermissionModel()

    var body: some View {
        Section {
            Toggle(NotificationSettingsText.toggle, isOn: $preferences.isEnabled)
            if permission.isBlocked {
                HStack(spacing: 8) {
                    Text(NotificationSettingsText.blocked)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(NotificationSettingsText.openSettings) {
                        permission.openSystemSettings()
                    }
                    .controlSize(.small)
                }
            }
            ForEach(NotificationKind.allCases) { kind in
                Toggle(kind.settingTitle, isOn: Binding(
                    get: { preferences.isOn(kind) },
                    set: { preferences.set(kind, isOn: $0) }
                ))
                .padding(.leading, 20)
                .disabled(!preferences.isEnabled)
            }
        } header: {
            Text(NotificationSettingsText.header)
        } footer: {
            SettingsCaption(NotificationSettingsText.footer)
        }
        // Coming back from System Settings, the Settings window becomes key again.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await permission.refresh() }
        }
        .task {
            await permission.refresh()
        }
    }
}

/// Sync between Macs: the switch with what syncs under it, when the last sync was, Export… and
/// Import…, and what stays on this Mac. An error is one red line under the group.
private struct SyncSettingsSection: View {
    @ObservedObject var sync: SettingsSync

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { sync.isEnabled }, set: { sync.setEnabled($0) })) {
                Text(SettingsSyncText.toggle)
                Text(SettingsSyncText.whatSyncs)
            }
            .disabled(!sync.isEnabled && !sync.isICloudDriveAvailable)

            // Redrawn every 30 seconds, so "just now" moves on to "1 minute ago".
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(SettingsSyncText.lastSynced(sync.lastSynced, with: sync.otherMacName, now: context.date))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Export…") { sync.chooseExportFile() }
                Button("Import…") { sync.chooseImportFile() }
                Spacer()
            }
            if let message = sync.importMessage {
                Text(message)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(SettingsSyncText.header)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let error = sync.displayedError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SettingsCaption(SettingsSyncText.keychainCaption)
            }
        }
        .onAppear { sync.refreshAvailability() }
    }
}

// MARK: - Audio

private struct AudioSettingsPane: View {
    @ObservedObject var preferences: AudioPreferences
    @ObservedObject var sessions: SettingsSessionsModel

    @State private var inputDevices: [CoreAudioDeviceInfo] = []
    @State private var outputDevices: [CoreAudioDeviceInfo] = []
    @State private var isReconnecting = false

    var body: some View {
        SettingsPane(tab: .audio, fallbackHeight: AudioSettingsPane.fallbackHeight(
            connected: sessions.connectedCount > 0,
            microphoneDenied: sessions.isMicrophoneAccessDenied
        )) {
            Section {
                Toggle("Audio", isOn: $preferences.audioEnabled)
                    .help("Play the target's audio. Takes effect on the next connect.")
                Picker("Play audio from", selection: $preferences.playbackScope) {
                    ForEach(AudioPreferences.PlaybackScope.allCases) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
                .help("Applies to every window, at once. With \"Active window only\", the other windows stay connected and keep recording their audio; only this Mac's speakers skip them.")
            }

            Section {
                Toggle("Microphone", isOn: $preferences.micEnabled)
                    .help("Send this Mac's microphone to the target as its USB microphone. The device carries it on the audio session, so this also opens audio; playback stays muted while Audio is off. Takes effect on the next connect. Only the active window sends it; the others send silence.")
                if sessions.isMicrophoneAccessDenied {
                    Text("macOS refused microphone access. Allow Overlook under System Settings › Privacy & Security › Microphone, then reconnect.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Picker("Microphone device", selection: $preferences.inputDeviceUID) {
                    Text("System Default").tag("")
                    if !preferences.inputDeviceUID.isEmpty,
                       inputDevices.contains(where: { $0.uid == preferences.inputDeviceUID }) == false {
                        Text("Unavailable").tag(preferences.inputDeviceUID)
                    }
                    ForEach(inputDevices, id: \.uid) { device in
                        Text(device.name).tag(device.uid)
                    }
                }

                Picker("Output device", selection: $preferences.outputDeviceUID) {
                    Text("System Default").tag("")
                    if !preferences.outputDeviceUID.isEmpty,
                       outputDevices.contains(where: { $0.uid == preferences.outputDeviceUID }) == false {
                        Text("Unavailable").tag(preferences.outputDeviceUID)
                    }
                    ForEach(outputDevices, id: \.uid) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
            } footer: {
                SettingsCaption("Audio, Microphone and the two devices take effect the next time a window connects. Play audio from applies at once.")
            }

            if sessions.connectedCount > 0 {
                Section {
                    HStack {
                        Text("Reconnect required")
                        Spacer()
                        Button(sessions.connectedCount == 1 ? "Reconnect Window" : "Reconnect \(sessions.connectedCount) Windows") {
                            isReconnecting = true
                            Task {
                                await sessions.reconnectConnectedWindows()
                                isReconnecting = false
                            }
                        }
                        .disabled(isReconnecting)
                    }
                } footer: {
                    SettingsCaption("Windows already connected keep the audio they connected with until they reconnect.")
                }
            }
        }
        .onAppear(perform: refreshDevices)
    }

    /// The height on macOS 14, where the form can't be measured: room for every row this state
    /// shows, with some to spare.
    static func fallbackHeight(connected: Bool, microphoneDenied: Bool) -> CGFloat {
        310 + (connected ? 90 : 0) + (microphoneDenied ? 50 : 0)
    }

    private func refreshDevices() {
        inputDevices = CoreAudioDevices.listInputDevices()
        outputDevices = CoreAudioDevices.listOutputDevices()
    }
}

// MARK: - Capture

private struct CaptureSettingsPane: View {
    @ObservedObject var preferences: CapturePreferences

    var body: some View {
        SettingsPane(tab: .capture, fallbackHeight: 340) {
            Section {
                Picker("Record", selection: $preferences.recordingMode) {
                    ForEach(RecordingMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .help("What the next recording keeps.")
                Picker("Video codec", selection: $preferences.videoCodec) {
                    ForEach(RecordingVideoCodec.allCases) { codec in
                        Text(codec.title).tag(codec)
                    }
                }
                .help("Applies to the next recording. Audio is always AAC.")
            }

            Section {
                CaptureFolderRow(preferences: preferences, folder: .screenshots)
                CaptureFolderRow(preferences: preferences, folder: .recordings)
            }

            Section {
                Toggle("Outline the capture region on the video", isOn: $preferences.showsRegionOutline)
                    .help("Off hides the dashed outline only; the region stays in effect")
            } footer: {
                SettingsCaption("⇧⌘S saves a screenshot; ⇧⌘R starts and stops a recording. Both work while keys are being sent to the target, so the target never sees them. A capture region, chosen from the toolbar or Capture › Select Capture Region…, limits both to part of the screen until it is turned off or Overlook quits.")
            }
        }
    }
}

/// One folder: its name, the current path (click to open it in Finder), Choose…, and back to the
/// default.
private struct CaptureFolderRow: View {
    @ObservedObject var preferences: CapturePreferences
    let folder: CaptureManager.Folder

    var body: some View {
        let url = preferences.folderURL(folder)
        LabeledContent(folder.title) {
            HStack(spacing: 6) {
                Button(action: { preferences.revealFolder(folder) }) {
                    Text(CaptureManager.displayPath(url))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .help("Open \(url.path) in Finder")

                Button("Choose…") {
                    preferences.chooseFolder(folder)
                }
                .controlSize(.small)

                Button(action: { preferences.resetFolder(folder) }) {
                    Image(systemName: "arrow.counterclockwise")
                }
                .controlSize(.small)
                .disabled(url.standardizedFileURL == folder.defaultURL.standardizedFileURL)
                .help("Use the default folder, \(CaptureManager.displayPath(folder.defaultURL))")
            }
        }
    }
}

// MARK: - Input

/// Overlook's own keyboard shortcuts, for the read-only list in Settings › Input.
struct OverlookShortcut: Identifiable, Equatable {
    let keys: String
    let action: String

    var id: String { keys }

    /// The chords keyboard capture keeps for Overlook (`InputManager.InterceptedChord`), then the
    /// chord that releases a captured pointer.
    static let all: [OverlookShortcut] = InputManager.InterceptedChord.allCases.map {
        OverlookShortcut(keys: $0.keysText, action: $0.actionTitle)
    } + [
        OverlookShortcut(keys: "⌃⌥", action: "Release the captured pointer (relative mode; press and let go)"),
    ]
}

extension InputManager.InterceptedChord {
    /// How the chord is written in menus: "⇧⌘C".
    var keysText: String {
        switch self {
        case .copyMode: return "⇧⌘C"
        case .paste: return "⇧⌘V"
        case .pasteSlowly: return "⌥⇧⌘V"
        case .saveScreenshot: return "⇧⌘S"
        case .toggleRecording: return "⇧⌘R"
        case .copyTextFromArea: return "⇧⌘T"
        case .toggleFullScreenControls: return "⌃⌥⌘B"
        case .toggleViewOnly: return "⇧⌘M"
        case .toggleCleanView: return "⌃⌘C"
        case .quit: return "⌘Q"
        }
    }

    /// What the chord does, for Settings › Input.
    var actionTitle: String {
        switch self {
        case .copyMode: return "Toggle OCR selection"
        case .paste: return "Paste the Mac clipboard to the target"
        case .pasteSlowly: return "Paste the Mac clipboard to the target slowly"
        case .saveScreenshot: return "Save a screenshot"
        case .toggleRecording: return "Start or stop a recording"
        case .copyTextFromArea: return "Copy text from an area of the screen"
        case .toggleFullScreenControls: return "Show or hide the full-screen controls"
        case .toggleViewOnly: return "Toggle view only"
        case .toggleCleanView: return "Toggle clean view"
        case .quit: return "Quit Overlook"
        }
    }
}

/// The text of the "Scrolling" section in Settings › Input.
enum ScrollingSettingsText {
    static let header = "Scrolling"
    static let slider = "Trackpad scroll speed"
    static let slower = "Slower"
    static let faster = "Faster"
    static let footer = "For trackpads and Magic Mouse. A mouse with a clicky wheel sends one step per click. Applies at once in every window."

    /// The speed as the slider shows it: "1.00×".
    static func value(_ speed: Double) -> String {
        String(format: "%.2f×", speed)
    }
}

/// The text of the "macOS shortcuts" section in Settings › Input.
enum SystemShortcutsSettingsText {
    static let header = "macOS shortcuts"
    static let toggle = "Send macOS shortcuts to the target"
    static let accessRow = "Accessibility access"
    static let allowed = "Allowed"
    static let notAllowed = "Not allowed"
    static let openSettings = "Open Accessibility Settings…"
    static let footer = "While keys are going to the target, ⌘Tab, ⌘Space, Mission Control and ⇧⌘3/4/5 go to the target instead of this Mac. Overlook's own shortcuts below still stay here. Power, Touch ID and password fields can't be caught."
}

/// The text of the "Keyboard actions" section in Settings › Input.
enum RemoteKeyboardActionsSettingsText {
    static let header = "Keyboard actions"
    static let footer = "Shortcuts of your own that work while keys are going to the target, in every window and for every KVM. Click a shortcut to record one with ⌘, ⌃ or ⌥; Escape cancels. None is set until you record it, and Overlook's shortcuts below can't be used."
    static let none = "None"
    static let recording = "Press shortcut…"
}

/// One action's shortcut: a button that records a new one, and one that clears it.
private struct RemoteKeyboardShortcutRow: View {
    let action: RemoteKeyboardAction
    @ObservedObject var preferences: InputPreferences

    @State private var isRecording = false
    @State private var message: String?
    @State private var keyMonitor: Any?

    private var shortcut: RemoteKeyboardShortcut? {
        preferences.remoteKeyboardShortcuts[action]
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: 6) {
                Button(isRecording ? RemoteKeyboardActionsSettingsText.recording : (shortcut?.displayString ?? RemoteKeyboardActionsSettingsText.none)) {
                    isRecording ? stopRecording() : startRecording()
                }
                .monospaced()
                .frame(minWidth: 120)
                .help("Click to record a shortcut")
                .accessibilityLabel("\(action.title) shortcut")
                .accessibilityValue(isRecording ? "Recording" : (shortcut?.displayString ?? RemoteKeyboardActionsSettingsText.none))

                Button {
                    stopRecording()
                    set(nil)
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.borderless)
                .disabled(shortcut == nil)
                .help("Clear the shortcut")
                .accessibilityLabel("Clear \(action.title) shortcut")
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onDisappear { stopRecording() }
    }

    private func set(_ new: RemoteKeyboardShortcut?) {
        var updated = preferences.remoteKeyboardShortcuts
        if let new, let error = updated.validationError(for: new, action: action, layouts: SystemShortcutLayouts()) {
            message = error
            return
        }
        message = nil
        updated.set(new, for: action)
        preferences.remoteKeyboardShortcuts = updated
    }

    private func startRecording() {
        message = nil
        isRecording = true
        // Takes the key before menus and controls see it, so ⌘Q or ⌘W is recorded (and turned
        // down) rather than acted on.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                record(event)
            }
            return nil
        }
    }

    private func stopRecording() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        isRecording = false
    }

    private func record(_ event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape), event.modifierFlags.intersection(InputManager.chordModifiers).isEmpty {
            stopRecording()
            return
        }
        guard !RemoteKeyboardShortcut.isModifierKey(event.keyCode) else { return }
        let recorded = RemoteKeyboardShortcut(keyCode: event.keyCode, modifiers: event.modifierFlags)
        if recorded.modifiers.intersection([.command, .control, .option]).isEmpty {
            // Keeps recording until a combination with ⌘, ⌃ or ⌥ comes.
            message = "Use ⌘, ⌃ or ⌥ in the shortcut."
            return
        }
        stopRecording()
        set(recorded)
    }
}

private struct InputSettingsPane: View {
    @ObservedObject var preferences: InputPreferences
    @StateObject private var access = AccessibilityAccessModel()

    var body: some View {
        SettingsPane(tab: .input, fallbackHeight: 900) {
            Section {
                LabeledContent("Local sensitivity") {
                    HStack {
                        Slider(
                            value: $preferences.relativeSensitivity,
                            in: InputPreferences.sensitivityRange,
                            step: InputPreferences.sensitivityStep
                        )
                        .labelsHidden()
                        .frame(width: 200)
                        Text(String(format: "%.2f×", preferences.relativeSensitivity))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }
                .help("Multiplier on mouse movement while the pointer is captured. At 1.00× the remote cursor travels the same on-screen distance your local cursor would have — or, with unaccelerated input on, the target receives your mouse's raw counts unchanged.")

                Toggle("Unaccelerated input (experimental)", isOn: $preferences.useUnacceleratedRelativeInput)
                    .help("Send the mouse's raw movement counts instead of macOS-accelerated movement, so the target applies its own pointer settings once, as with a directly attached mouse. Falls back to accelerated movement when the system does not provide counts. Expect to re-tune sensitivity.")
            } header: {
                Text("Relative mode on this Mac")
            } footer: {
                SettingsCaption("Applies at once in every window. Click the video to capture the pointer; press and let go of ⌃⌥ to release it.")
            }

            Section {
                LabeledContent(ScrollingSettingsText.slider) {
                    HStack {
                        Text(ScrollingSettingsText.slower)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(
                            value: $preferences.trackpadScrollSpeed,
                            in: InputPreferences.trackpadScrollSpeedRange,
                            step: InputPreferences.trackpadScrollSpeedStep
                        )
                        .labelsHidden()
                        .frame(width: 140)
                        Text(ScrollingSettingsText.faster)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(ScrollingSettingsText.value(preferences.trackpadScrollSpeed))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            } header: {
                Text(ScrollingSettingsText.header)
            } footer: {
                SettingsCaption(ScrollingSettingsText.footer)
            }

            Section {
                Toggle(SystemShortcutsSettingsText.toggle, isOn: $preferences.sendsSystemShortcuts)
                    .help("Needs Accessibility access. Applies at once in every window.")
                LabeledContent(SystemShortcutsSettingsText.accessRow) {
                    if access.isAllowed {
                        Label(SystemShortcutsSettingsText.allowed, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            Text(SystemShortcutsSettingsText.notAllowed)
                                .foregroundStyle(.secondary)
                            Button(SystemShortcutsSettingsText.openSettings) {
                                access.request()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            } header: {
                Text(SystemShortcutsSettingsText.header)
            } footer: {
                SettingsCaption(SystemShortcutsSettingsText.footer)
            }

            Section {
                ForEach(RemoteKeyboardAction.allCases) { action in
                    RemoteKeyboardShortcutRow(action: action, preferences: preferences)
                }
            } header: {
                Text(RemoteKeyboardActionsSettingsText.header)
            } footer: {
                SettingsCaption(RemoteKeyboardActionsSettingsText.footer)
            }

            Section {
                ForEach(OverlookShortcut.all) { shortcut in
                    LabeledContent(shortcut.action) {
                        Text(shortcut.keys)
                            .monospaced()
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Overlook's shortcuts")
            } footer: {
                SettingsCaption("These stay with Overlook while keys are being sent to the target, so the target never receives them. Every other shortcut, ⌘C and ⌘V included, goes to the target then.")
            }
        }
        // Coming back from System Settings, the Settings window becomes key again.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            access.refresh()
        }
        .onAppear {
            access.refresh()
        }
    }
}

// MARK: - Network

/// The lines under the "Video and audio addresses" pop-up.
enum MediaAddressesCaption {
    /// What each choice does and, when a connected window was made with a different choice than
    /// the one selected, when the selected one applies. `inEffect` holds the choice each connected
    /// window connected with.
    static func lines(selected: MediaAddresses, inEffect: [MediaAddresses]) -> [String] {
        var lines = [
            "Chosen network only: video and audio use the same network as the address you connected through (LAN or Tailscale).",
            "All addresses: the KVM may pick any network both sides share.",
        ]
        if inEffect.contains(where: { $0 != selected }) {
            lines.append("Takes effect the next time you connect.")
        }
        return lines
    }
}

private struct NetworkSettingsPane: View {
    @ObservedObject var preferences: NetworkPreferences
    @ObservedObject var sessions: SettingsSessionsModel

    var body: some View {
        SettingsPane(tab: .network, fallbackHeight: 170) {
            Section {
                Picker("Video and audio addresses", selection: $preferences.mediaAddresses) {
                    ForEach(MediaAddresses.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(
                        MediaAddressesCaption.lines(selected: preferences.mediaAddresses, inEffect: sessions.mediaAddressesInEffect),
                        id: \.self
                    ) { line in
                        SettingsCaption(line)
                    }
                }
            }
        }
    }
}
