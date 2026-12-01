import AppKit
import SwiftUI

// MARK: - View only

/// The toolbar's eye, between Connections and Fit window to guest: lit while this window is view
/// only (`InputManager.isViewOnly`). Clicking it turns view only on or off, as ⇧⌘M and View › View
/// Only do. Greyed out while disconnected, unless it is still on.
struct ViewOnlyToggle: View {
    @EnvironmentObject var session: ConsoleSession
    @EnvironmentObject var inputManager: InputManager
    let isConnected: Bool

    var body: some View {
        Toggle(isOn: Binding(
            get: { inputManager.isViewOnly },
            set: { session.setViewOnly($0) }
        )) {
            Image(systemName: ViewModeCommands.viewOnlySymbol)
                .consoleControlIcon()
        }
        .toggleStyle(.button)
        .disabled(!isConnected && !inputManager.isViewOnly)
        .help(inputManager.isViewOnly
              ? "Leave View Only (⇧⌘M): keys and the mouse go to the target again"
              : "View Only (⇧⌘M): watch the target without sending it keys, clicks or scrolls")
        .accessibilityLabel("View Only")
    }
}

/// View › View Only (⇧⌘M) and View › Clean View (⌃⌘C), each with a check mark while it is on in
/// the key window, then View › Show Stats, on or off for every window on this Mac. They sit after
/// the panel entries and before the toolbar's and full-screen items.
///
/// While keys are going to the target the menus never see ⇧⌘M or ⌃⌘C, so `InputManager` keeps
/// them and the session acts on them. With view only on, capture is off and this item's own key
/// equivalent turns it off again.
struct ViewModeCommands: Commands {
    @FocusedObject private var session: ConsoleSession?
    @FocusedObject private var inputManager: InputManager?
    @FocusedObject private var connection: SessionConnection?
    @FocusedObject private var windowState: ConsoleWindowState?
    @AppStorage(StreamStatsOverlay.showStatsKey) private var showsStats = false

    static let viewOnlyTitle = "View Only"
    static let viewOnlySymbol = "eye"
    static let cleanViewTitle = "Clean View"

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Toggle(Self.viewOnlyTitle, isOn: Binding(
                get: { inputManager?.isViewOnly ?? false },
                set: { _ in
                    // A menu key equivalent fires on every auto-repeat: holding ⇧⌘M must not
                    // turn view only on and off over and over.
                    guard NSApp.currentEvent.map(Self.isKeyRepeat) != true else { return }
                    session?.toggleViewOnly()
                }
            ))
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(!Self.canToggleViewOnly(
                hasSession: session != nil,
                isViewOnly: inputManager?.isViewOnly ?? false,
                connectedDevice: connection?.connectedDevice
            ))

            Toggle(Self.cleanViewTitle, isOn: Binding(
                get: { windowState?.isCleanView ?? false },
                set: { _ in
                    guard NSApp.currentEvent.map(Self.isKeyRepeat) != true else { return }
                    windowState?.toggleCleanView()
                }
            ))
            .keyboardShortcut("c", modifiers: [.control, .command])
            // Not in full screen; entering full screen ends it.
            .disabled(!(windowState?.canToggleCleanView ?? false))

            // The stats over the video's top-right corner, while connected and not in clean view.
            Toggle(StreamStatsOverlay.menuTitle, isOn: $showsStats)

            Divider()
        }
    }

    /// Whether View Only is enabled: the key window has a session, and it is connected or still
    /// view only (so it can always be turned off).
    static func canToggleViewOnly(hasSession: Bool, isViewOnly: Bool, connectedDevice: KVMDevice?) -> Bool {
        hasSession && (isViewOnly || connectedDevice != nil)
    }

    /// An auto-repeat of a held key.
    static func isKeyRepeat(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.isARepeat
    }
}
