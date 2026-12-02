import SwiftUI
import AppKit
import Combine

@MainActor
class MenuBarAgent: NSObject, ObservableObject {
    private var statusItem: NSStatusItem?
    /// The status menu, built by `createMenu`.
    private(set) var menu: NSMenu?
    private var popover: NSPopover?
    /// Stops the screen pictures when the popover closes (`ScreenThumbnailStore`).
    private var popoverCloseObserver: NSObjectProtocol?

    private let kvmDeviceManager: KVMDeviceManager
    private let registry: SessionRegistry
    private let showMainWindow: () -> Void

    /// The console the status menu acts on: the active one (the key window's, or the last to have
    /// been key). Nil while no console window is open.
    private var session: ConsoleSession? { registry.activeSession }

    /// What the status menu lists about the sessions, kept current from the registry.
    private let menuState: StatusMenuState

    // The status menu's items that change with the sessions. The rest are fixed.
    private var connectedHeaderItem: NSMenuItem?
    /// The items under "Connected": one per connected session, or a placeholder.
    private var connectedItems: [NSMenuItem] = []
    private var screenshotItem: NSMenuItem?
    private var recordItem: NSMenuItem?
    private var disconnectItem: NSMenuItem?
    private var devicesItem: NSMenuItem?

    
    @Published var isConnected = false
    /// A connected KVM has a firmware update on offer: an orange dot on the icon.
    private var hasFirmwareUpdate = false
    /// The worst connected session's connection: the icon is amber while slow, red while lost.
    private var health: StatusMenuModel.Health = .good
    @Published var currentDevice: KVMDevice?
    @Published var availableDevices: [KVMDevice] = []
    
    private var cancellables = Set<AnyCancellable>()
    /// The subscriptions to the active session, replaced when another session becomes active.
    private var sessionCancellables = Set<AnyCancellable>()

    init(
        registry: SessionRegistry,
        showMainWindow: @escaping () -> Void
    ) {
        self.kvmDeviceManager = registry.catalog
        self.registry = registry
        self.showMainWindow = showMainWindow
        self.menuState = StatusMenuState(registry: registry)
        super.init()
    }
    
    func setup() {
        createStatusItem()
        createMenu()
        bindManagers()
    }

    private func bindManagers() {
        availableDevices = kvmDeviceManager.availableDevices
        updateDeviceMenu()

        kvmDeviceManager.$availableDevices
            .sink { [weak self] devices in
                guard let self else { return }
                self.availableDevices = devices
                self.updateDeviceMenu()
            }
            .store(in: &cancellables)

        // The popover follows whichever session is active. `@Published` fires in `willSet`, so the
        // new session is taken from the emitted value.
        registry.$activeSession
            .sink { [weak self] session in
                self?.bind(to: session)
            }
            .store(in: &cancellables)

        // The menu's session items, the action titles and the icon follow every session: one
        // connecting or disconnecting, starting or stopping a recording, or becoming active.
        // The model is published in `willSet` too, so it is applied as emitted.
        menuState.$model
            .sink { [weak self] model in
                self?.apply(model)
            }
            .store(in: &cancellables)
    }

    private func bind(to session: ConsoleSession?) {
        sessionCancellables.removeAll()
        if let popover {
            popover.contentViewController = makePopoverContent()
        }

        guard let session else {
            currentDevice = nil
            updateDeviceMenu()
            return
        }

        session.connection.$connectedDevice
            .sink { [weak self] device in
                guard let self else { return }
                // `@Published` fires in `willSet`: the connection still holds the previous device
                // here, so the Devices checkmark takes the emitted value rather than reading it back.
                self.currentDevice = device
                self.updateDeviceMenu()
            }
            .store(in: &sessionCancellables)
    }

    /// Brings the status menu's session items, action titles and enabled states, and the icon, in
    /// line with `model`. Items are updated in place, so an open menu changes under the pointer
    /// rather than closing.
    private func apply(_ model: StatusMenuModel) {
        isConnected = model.isAnyConnected
        hasFirmwareUpdate = model.hasAnyFirmwareUpdate
        health = model.health
        updateStatusIcon()

        screenshotItem?.isEnabled = model.canSaveScreenshot
        recordItem?.title = model.recordingTitle
        recordItem?.isEnabled = model.canToggleRecording
        disconnectItem?.title = model.disconnectTitle
        disconnectItem?.isEnabled = model.canDisconnect

        guard let menu, let connectedHeaderItem else { return }
        for item in connectedItems {
            menu.removeItem(item)
        }
        connectedItems = makeConnectedItems(model)
        var index = menu.index(of: connectedHeaderItem) + 1
        for item in connectedItems {
            menu.insertItem(item, at: index)
            index += 1
        }
    }

    /// One item per connected session: its device, a checkmark on the active one, and a trailing
    /// marker while it records. Choosing one brings its window forward, which makes it active.
    private func makeConnectedItems(_ model: StatusMenuModel) -> [NSMenuItem] {
        guard model.isAnyConnected else {
            let none = NSMenuItem(title: StatusMenuModel.noneConnectedTitle, action: nil, keyEquivalent: "")
            none.isEnabled = false
            return [none]
        }
        return model.connected.map { entry in
            let item = NSMenuItem(title: entry.title, action: #selector(bringSessionForward(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.id
            item.state = entry.isActive ? .on : .off
            if entry.isRecording || entry.hasFirmwareUpdate {
                let title = NSMutableAttributedString(
                    string: entry.deviceName,
                    attributes: [.font: NSFont.menuFont(ofSize: 0)]
                )
                var markers: [(String, NSColor)] = []
                if entry.isRecording { markers.append((StatusMenuModel.recordingMarker, .systemRed)) }
                if entry.hasFirmwareUpdate { markers.append((StatusMenuModel.firmwareUpdateMarker, .systemOrange)) }
                for (marker, color) in markers {
                    title.append(NSAttributedString(string: "  ", attributes: [.font: NSFont.menuFont(ofSize: 0)]))
                    title.append(NSAttributedString(
                        string: marker,
                        attributes: [
                            .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                            .foregroundColor: color,
                        ]
                    ))
                }
                item.attributedTitle = title
            }
            return item
        }
    }

    @objc private func bringSessionForward(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? ObjectIdentifier,
              let session = registry.sessions.first(where: { ObjectIdentifier($0) == id })
        else { return }
        session.bringWindowForward()
    }
    
    private func createStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        
        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: "Overlook")
            button.action = #selector(statusItemClicked)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        
        updateStatusIcon()
    }
    
    /// Show Overlook; the connected sessions; the actions on the active one; then connecting and
    /// managing devices, OCR, Preferences and Quit. The session part is filled in by `apply`.
    ///
    /// Every item works by clicking it. None of the key equivalents is global: Overlook installs no
    /// system-wide key monitor, so they never act while another app is in front. (It once had one
    /// for ⇧⌘V, ⇧⌘O and ⇧⌘D; a global monitor cannot keep the keystroke from the frontmost app, so
    /// it fired alongside that app's own shortcuts.)
    func createMenu() {
        let menu = NSMenu()
        // Enabled states come from the model (`apply`), not from validation as the menu opens.
        menu.autoenablesItems = false
        self.menu = menu

        let showItem = NSMenuItem(title: StatusMenuModel.showTitle, action: #selector(showMainWindowAction), keyEquivalent: "")
        showItem.target = self
        menu.addItem(showItem)
        menu.addItem(NSMenuItem.separator())

        // Connected sessions
        let header = NSMenuItem.sectionHeader(title: StatusMenuModel.connectedHeader)
        connectedHeaderItem = header
        menu.addItem(header)
        menu.addItem(NSMenuItem.separator())

        // Actions on the active session. The key equivalents shown are the Capture menu's. This
        // menu is attached to the status item only while it is open (`statusItemClicked`) and is
        // never in the main menu, so ⇧⌘S and ⇧⌘R reach these items only while it is open (AppKit
        // matches an open menu's key equivalents); the rest of the time the chord is the Capture
        // menu's, for the key console window.
        let screenshotItem = NSMenuItem(title: StatusMenuModel.screenshotTitle, action: #selector(saveScreenshot), keyEquivalent: "s")
        screenshotItem.keyEquivalentModifierMask = [.command, .shift]
        screenshotItem.target = self
        self.screenshotItem = screenshotItem
        menu.addItem(screenshotItem)

        let recordItem = NSMenuItem(title: "Start Recording", action: #selector(toggleRecording), keyEquivalent: "r")
        recordItem.keyEquivalentModifierMask = [.command, .shift]
        recordItem.target = self
        self.recordItem = recordItem
        menu.addItem(recordItem)

        let disconnectItem = NSMenuItem(title: "Disconnect", action: #selector(disconnectAction), keyEquivalent: "")
        disconnectItem.target = self
        self.disconnectItem = disconnectItem
        menu.addItem(disconnectItem)

        menu.addItem(NSMenuItem.separator())

        // Devices: connecting (routed like every connect from here, `connectFromMenu`), adding,
        // forgetting and removing.
        let devicesItem = NSMenuItem(title: "Devices", action: nil, keyEquivalent: "")
        devicesItem.submenu = createDeviceMenu()
        self.devicesItem = devicesItem
        menu.addItem(devicesItem)

        let connectItem = NSMenuItem(title: "Quick Connect", action: #selector(showQuickConnect), keyEquivalent: "k")
        connectItem.target = self
        menu.addItem(connectItem)

        let scanItem = NSMenuItem(title: "Scan for Devices", action: #selector(scanForDevices), keyEquivalent: "d")
        scanItem.keyEquivalentModifierMask = [.command, .shift]
        scanItem.target = self
        menu.addItem(scanItem)

        menu.addItem(NSMenuItem.separator())

        // OCR toggle
        let ocrItem = NSMenuItem(title: "Enable OCR", action: #selector(toggleOCR), keyEquivalent: "o")
        ocrItem.target = self
        ocrItem.tag = 200
        menu.addItem(ocrItem)

        menu.addItem(NSMenuItem.separator())

        // Preferences
        let prefsItem = NSMenuItem(title: "Preferences...", action: #selector(showPreferences), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)

        menu.addItem(NSMenuItem.separator())

        // Quit
        let quitItem = NSMenuItem(title: "Quit Overlook", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        apply(menuState.model)
    }

    private func createDeviceMenu() -> NSMenu {
        let deviceMenu = NSMenu()
        
        let noDevicesItem = NSMenuItem(title: "No devices found", action: nil, keyEquivalent: "")
        noDevicesItem.tag = 300
        deviceMenu.addItem(noDevicesItem)
        
        return deviceMenu
    }
    
    private func updateDeviceMenu() {
        guard let deviceMenu = devicesItem?.submenu else { return }
        
        deviceMenu.removeAllItems()
        
        if availableDevices.isEmpty {
            let noDevicesItem = NSMenuItem(title: "No devices found", action: nil, keyEquivalent: "")
            noDevicesItem.tag = 300
            deviceMenu.addItem(noDevicesItem)
        } else {
            // As in the Connections panel: the nickname with the address after it, or the
            // address alone. Choosing one connects through its last-used address.
            let column = DeviceMenuTitle.column(for: availableDevices.map(DeviceMenuTitle.init))
            for device in availableDevices {
                let title = DeviceMenuTitle(device)
                let deviceItem = NSMenuItem(title: device.displayName, action: #selector(connectToDevice(_:)), keyEquivalent: "")
                deviceItem.attributedTitle = title.attributed(column: column)
                deviceItem.target = self
                deviceItem.representedObject = device
                
                // Checked when the active window shows it; choosing a device open in another
                // window brings that window forward instead.
                if let currentDevice, currentDevice.id == device.id || device.includes(currentDevice.address) {
                    deviceItem.state = .on
                }
                
                deviceMenu.addItem(deviceItem)
            }
        }
        
        deviceMenu.addItem(NSMenuItem.separator())

        // Forget saved devices
        let savedDevices = availableDevices.filter { $0.id.hasPrefix("saved-") }
        let forgetItem = NSMenuItem(title: "Forget Saved Device", action: nil, keyEquivalent: "")
        let forgetMenu = NSMenu()
        if savedDevices.isEmpty {
            forgetMenu.addItem(NSMenuItem(title: "No saved devices", action: nil, keyEquivalent: ""))
        } else {
            for device in savedDevices {
                let item = NSMenuItem(title: device.displayName, action: #selector(forgetDevice(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = device
                forgetMenu.addItem(item)
            }
        }
        forgetItem.submenu = forgetMenu
        deviceMenu.addItem(forgetItem)

        // Remove manual devices
        let manualDevices = availableDevices.filter { $0.id.hasPrefix("manual-") }
        let removeItem = NSMenuItem(title: "Remove Manual Device", action: nil, keyEquivalent: "")
        let removeMenu = NSMenu()
        if manualDevices.isEmpty {
            removeMenu.addItem(NSMenuItem(title: "No manual devices", action: nil, keyEquivalent: ""))
        } else {
            for device in manualDevices {
                let item = NSMenuItem(title: device.displayName, action: #selector(removeManualDevice(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = device
                removeMenu.addItem(item)
            }
        }
        removeItem.submenu = removeMenu
        deviceMenu.addItem(removeItem)
        
        deviceMenu.addItem(NSMenuItem.separator())
        
        let addDeviceItem = NSMenuItem(title: "Add Manual Device...", action: #selector(showAddDevice), keyEquivalent: "")
        addDeviceItem.target = self
        deviceMenu.addItem(addDeviceItem)
    }
    
    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else { return }
        
        if event.type == .rightMouseUp {
            // Show context menu
            statusItem?.menu = menu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        } else {
            // Show popover
            togglePopover(nil)
        }
    }

    @objc private func saveScreenshot() {
        session?.perform(.saveScreenshot)
    }

    @objc private func toggleRecording() {
        session?.perform(.toggleRecording)
    }

    /// The password, and with `asksForCode` the 6-digit code too. With a code to ask for and a
    /// saved password, the password may be left blank (returned empty) to use the saved one.
    /// `note` goes above the instructions (what was wrong last time); `savePassword` is the
    /// checkbox's starting state.
    private func promptForPassword(
        deviceName: String,
        asksForCode: Bool = false,
        hasSavedPassword: Bool = false,
        note: String? = nil,
        savePassword: Bool = false
    ) -> (password: String, save: Bool, code: String?)? {
        let alert = NSAlert()
        alert.messageText = asksForCode ? "Password and Code Required" : "Password Required"
        let instructions = asksForCode
            ? "\(deviceName) has two-factor sign-in on. Enter the 6-digit code from your authenticator app."
            : "Enter password for \(deviceName)"
        alert.informativeText = note.map { "\($0)\n\n\(instructions)" } ?? instructions
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")

        let height: CGFloat = asksForCode ? 76 : 46
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: height))

        let passwordField = NSSecureTextField(frame: NSRect(x: 0, y: height - 22, width: 260, height: 22))
        passwordField.placeholderString = asksForCode && hasSavedPassword ? "Password (blank uses the saved one)" : "Password"
        view.addSubview(passwordField)

        let codeField = NSTextField(frame: NSRect(x: 0, y: 24, width: 260, height: 22))
        codeField.placeholderString = "6-digit code"
        if asksForCode {
            view.addSubview(codeField)
        }

        let saveCheckbox = NSButton(checkboxWithTitle: "Save password for this device", target: nil, action: nil)
        saveCheckbox.frame = NSRect(x: 0, y: 0, width: 260, height: 18)
        saveCheckbox.state = savePassword ? .on : .off
        view.addSubview(saveCheckbox)
        alert.accessoryView = view
        alert.window.initialFirstResponder = passwordField

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return nil }

        let password = passwordField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if asksForCode {
            guard let code = SessionConnection.validCode(codeField.stringValue) else { return nil }
            guard !password.isEmpty || hasSavedPassword else { return nil }
            return (password, saveCheckbox.state == .on, code)
        }
        guard !password.isEmpty else { return nil }
        return (password, saveCheckbox.state == .on, nil)
    }

    /// "This is <device>": Add address, or Keep separate (also Escape).
    private func askToLink(_ prompt: DeviceLinkPrompt) -> DeviceLinkPrompt.Answer {
        let alert = NSAlert()
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        alert.alertStyle = .informational
        alert.addButton(withTitle: DeviceLinkPrompt.addTitle)
        let keep = alert.addButton(withTitle: DeviceLinkPrompt.keepTitle)
        keep.keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn ? .addAddress : DeviceLinkPrompt.escapeAnswer
    }

    private func showError(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
    
    @objc private func togglePopover(_ sender: Any?) {
        if let popover = popover, popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }
    
    private func showPopover() {
        guard let statusItem = statusItem else { return }
        
        if popover == nil {
            popover = NSPopover()
            popover?.contentSize = NSSize(width: 340, height: 400)
            popover?.behavior = .transient
            popover?.contentViewController = makePopoverContent()
            // However it closes (a click elsewhere, Esc, a row's action), the pictures stop.
            popoverCloseObserver = NotificationCenter.default.addObserver(
                forName: NSPopover.didCloseNotification,
                object: popover,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.registry.thumbnails.stopSamplingLiveVideo() }
            }
        }
        
        popover?.show(relativeTo: statusItem.button!.bounds, of: statusItem.button!, preferredEdge: .minY)
        // Pictures of the connected KVMs' screens, fresh as it opens and kept up while it is open.
        registry.thumbnails.startSamplingLiveVideo()
    }

    /// The popover's device list, showing `connection` — the active session's — as connected.
    private func makePopoverContent() -> NSViewController {
        NSHostingController(
            rootView: MenuBarView(
                kvmDeviceManager: kvmDeviceManager,
                registry: registry,
                menuState: menuState,
                thumbnails: registry.thumbnails,
                onShowSession: { [weak self] session in
                    session.bringWindowForward()
                    self?.closePopover()
                },
                onNewWindow: { [weak self] in self?.openNewWindow() },
                onConnect: { [weak self] device in
                    // Through the device's last-used address, as from the Devices menu.
                    self?.connectFromMenu(to: ConnectVia.plainConnect(device))
                },
                onDisconnect: { [weak self] session in
                    // The window connected to that device, which need not be the one in front.
                    session.disconnect()
                    self?.closePopover()
                }
            )
        )
    }
    
    private func closePopover() {
        popover?.performClose(nil)
    }
    
    @objc private func connectToDevice(_ sender: NSMenuItem) {
        guard let device = sender.representedObject as? KVMDevice else { return }
        // The catalog's entry now (its last-used address may have changed since the menu was
        // built), through its last-used address: one attempt, no fallback.
        let current = kvmDeviceManager.availableDevices.first { $0.id == device.id } ?? device
        connectFromMenu(to: ConnectVia.plainConnect(current))
    }

    /// A device open in a window already brings that window forward. Otherwise the connect goes to
    /// the active session if it is free, or to a new window if it is not (or none is open).
    private func connectFromMenu(to device: KVMDevice, password: String? = nil, savePassword: Bool = false) {
        let target: ConsoleSession
        switch registry.connectTarget(for: device) {
        case .bringForward(let open):
            open.bringWindowForward()
            closePopover()
            return
        case .connect(let active):
            target = active
        case .newWindow:
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
            guard let opened = registry.openWindow() else {
                showError(title: "Failed to connect", message: "Overlook could not open a window for \(device.displayName).")
                return
            }
            // The window opens to show this connect, not to choose a KVM.
            opened.isOpenedToConnect = true
            target = opened
        }
        Task { await connectSession(target, to: device, password: password, savePassword: savePassword) }
    }

    // MARK: Links and Shortcuts

    /// An `overlook://connect` link: connects to the saved KVM it names (`OverlookLink`), or says
    /// there is no such KVM and connects nowhere.
    func openLink(_ url: URL) {
        guard let link = OverlookLink.parse(url) else {
            NSApp.activate()
            showError(title: OverlookLink.unreadableTitle, message: OverlookLink.unreadableMessage)
            return
        }
        switch OverlookLink.resolve(link, in: kvmDeviceManager.availableDevices) {
        case .success(let device):
            connectFromOutside(to: device)
        case .failure(let failure):
            NSApp.activate()
            showError(title: failure.message, message: OverlookLink.failureHelp)
        }
    }

    /// A connect asked for by a link or a Shortcuts action, which connects without asking: a KVM
    /// open in a window brings that window forward, and any other connects in a new window. When
    /// Overlook was launched to connect and its first window has not appeared yet, there is
    /// nothing to open a new window with; that first window takes the connect instead.
    func connectFromOutside(to device: KVMDevice) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if let open = registry.session(showing: device) {
            open.bringWindowForward()
            return
        }
        if let opened = registry.openWindow() {
            // The window opens to show this connect, not to choose a KVM.
            opened.isOpenedToConnect = true
            Task { await connectSession(opened, to: device) }
            return
        }
        Task {
            guard let first = await firstWindowSession() else {
                showError(title: "Failed to connect", message: "Overlook could not open a window for \(device.displayName).")
                return
            }
            if let open = registry.session(showing: device) {
                open.bringWindowForward()
            } else if first.isIdle {
                await connectSession(first, to: device)
            } else if let opened = registry.openWindow() {
                opened.isOpenedToConnect = true
                await connectSession(opened, to: device)
            }
        }
    }

    /// The first console window's session once it has appeared, or nil if none has after
    /// `timeout` seconds.
    private func firstWindowSession(timeout: TimeInterval = 10) async -> ConsoleSession? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let first = registry.sessions.first {
                return first
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return nil
    }

    /// The steps are the session's (`ConsoleSession.connect`), shared with the window; what the
    /// agent adds is modal alerts for the outcomes. A connect the device refuses opens the password
    /// prompt; after a typed password or code it says those were not accepted, and asks again
    /// until they are taken or the prompt is cancelled.
    private func connectSession(
        _ session: ConsoleSession,
        to device: KVMDevice,
        password: String? = nil,
        savePassword: Bool = false,
        twoFactorCode: String? = nil
    ) async {
        // A window the agent has just asked for has not appeared yet; it comes forward on its own.
        NSApp.activate()
        session.bringWindowForward()
        // Before the connect saves it: the saved device the address belonged to, if any.
        let savedBefore = kvmDeviceManager.savedDevice(containing: device.address)

        let outcome = await session.connect(to: device, password: password, savePassword: savePassword, twoFactorCode: twoFactorCode) { _ in
            closePopover()
        }

        switch outcome {
        case .connected(let connected, let streamError):
            if streamError is NativeWebRTCVideoModeError {
                showError(title: "Video mode not supported", message: NativeWebRTCVideoModeError.message)
            } else if let streamError {
                // still consider ourselves connected at the API layer
                showError(title: "WebRTC connect failed", message: String(describing: streamError))
            }
            if let prompt = DeviceLinkPrompt.after(connecting: connected, savedBefore: savedBefore, catalog: kvmDeviceManager) {
                // Add address while the device is open in another window brings that window
                // forward and disconnects this one (`ConsoleSession.answerLink`).
                session.answerLink(prompt, askToLink(prompt))
            }
        case .needsPassword:
            let note = outcome.rejectionNote(typedPassword: password != nil, typedCode: twoFactorCode != nil)
            guard let entry = promptForPassword(deviceName: device.displayName, note: note, savePassword: savePassword) else { return }
            await connectSession(session, to: device, password: entry.password, savePassword: entry.save)
        case .needsTwoFactorCode:
            let note = outcome.rejectionNote(typedPassword: password != nil, typedCode: twoFactorCode != nil)
            let hasSaved = kvmDeviceManager.savedPassword(for: device) != nil
            guard let entry = promptForPassword(
                deviceName: device.displayName,
                asksForCode: true,
                hasSavedPassword: hasSaved,
                note: note,
                savePassword: savePassword
            ) else { return }
            await connectSession(
                session,
                to: device,
                password: entry.password.isEmpty ? nil : entry.password,
                savePassword: entry.save,
                twoFactorCode: entry.code
            )
        case .certificateChanged(let host, let port, let fingerprint):
            let error = KVMError.certificateChanged(host: host, port: port, fingerprint: fingerprint)
            showError(title: "Failed to connect", message: String(describing: error))
        case .failed(let error):
            showError(
                title: "Failed to connect",
                message: ConnectVia.failureMessage(
                    address: device.address,
                    deviceHasOtherAddresses: device.addresses.contains { $0 != device.address },
                    error: error
                )
            )
        case .openElsewhere(let other):
            // Another window got there between choosing the target and connecting.
            other.bringWindowForward()
            closePopover()
        case .cancelled:
            break
        }
    }

    @objc private func disconnectAction() {
        disconnectSession()
    }

    private func disconnectSession() {
        session?.disconnect()
        closePopover()
    }
    
    @objc private func showQuickConnect() {
        let alert = NSAlert()
        alert.messageText = "Quick Connect"
        alert.informativeText = "Enter the IP/host and port of your KVM device"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")

        let view = NSView()
        view.frame = NSRect(x: 0, y: 0, width: 260, height: 110)

        let hostField = NSTextField(frame: NSRect(x: 0, y: 80, width: 260, height: 22))
        hostField.placeholderString = "Host or IP (optionally host:port)"

        let portField = NSTextField(frame: NSRect(x: 0, y: 52, width: 260, height: 22))
        portField.placeholderString = "Port"
        portField.stringValue = "443"
        portField.integerValue = 443

        let passwordField = NSSecureTextField(frame: NSRect(x: 0, y: 24, width: 260, height: 22))
        passwordField.placeholderString = "Password (optional)"

        let saveCheckbox = NSButton(checkboxWithTitle: "Save password for this device", target: nil, action: nil)
        saveCheckbox.frame = NSRect(x: 0, y: 0, width: 260, height: 18)

        view.addSubview(hostField)
        view.addSubview(portField)
        view.addSubview(passwordField)
        view.addSubview(saveCheckbox)
        alert.accessoryView = view

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        guard !hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let address: DeviceAddress
        switch AddressInput.parse(hostField.stringValue, port: portField.stringValue) {
        case .success(let parsed):
            address = parsed
        case .failure(let problem):
            showError(title: "Quick Connect", message: problem.message)
            return
        }
        // An address of a saved device connects as that device, through that address.
        let device = kvmDeviceManager.device(forTyped: address)
        let password = passwordField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let savePassword = saveCheckbox.state == .on

        connectFromMenu(to: device, password: password.isEmpty ? nil : password, savePassword: savePassword)
    }
    
    @objc private func scanForDevices() {
        kvmDeviceManager.scanForDevices()
    }
    
    @objc private func toggleOCR() {
        session?.perform(.toggleCopyMode)
        
        // Update menu item
        if let ocrItem = menu?.items.first(where: { $0.tag == 200 }) {
            ocrItem.title = ocrItem.title.contains("Enable") ? "Disable OCR" : "Enable OCR"
        }
    }
    
    @objc private func showPreferences() {
        showMainWindow()
    }
    
    @objc private func showAddDevice() {
        // Show add device dialog
        let alert = NSAlert()
        alert.messageText = "Add Manual Device"
        alert.informativeText = "Enter the IP address and port of your KVM device"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        
        // Add text fields for IP and port
        let view = NSView()
        view.frame = NSRect(x: 0, y: 0, width: 200, height: 60)
        
        let ipField = NSTextField(frame: NSRect(x: 0, y: 30, width: 200, height: 20))
        ipField.placeholderString = "IP Address"
        ipField.stringValue = ""
        
        let portField = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
        portField.placeholderString = "Port"
        portField.stringValue = "8443"
        portField.integerValue = 8443
        
        view.addSubview(ipField)
        view.addSubview(portField)
        
        alert.accessoryView = view
        
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            switch AddressInput.parse(ipField.stringValue, port: portField.stringValue) {
            case .success(let address):
                // An address a saved device already has is that device; nothing to add.
                if kvmDeviceManager.savedDevice(containing: address) == nil {
                    _ = kvmDeviceManager.addManualDevice(host: address.host, port: address.port, type: .glinetComet)
                }
            case .failure(let problem):
                showError(title: "Add Manual Device", message: problem.message)
            }
        }
    }

    @objc private func forgetDevice(_ sender: NSMenuItem) {
        guard let device = sender.representedObject as? KVMDevice else { return }
        forget(device)
    }

    @objc private func removeManualDevice(_ sender: NSMenuItem) {
        guard let device = sender.representedObject as? KVMDevice else { return }
        remove(device)
    }

    /// Refused while any window shows the device, not only the active one: the catalog would
    /// pull it out from under that window's session.
    private func forget(_ device: KVMDevice) {
        if registry.session(showing: device) != nil {
            showError(title: "Cannot forget", message: "Disconnect before forgetting this device.")
            return
        }
        kvmDeviceManager.forgetDevice(device)
    }

    private func remove(_ device: KVMDevice) {
        if registry.session(showing: device) != nil {
            showError(title: "Cannot remove", message: "Disconnect before removing this device.")
            return
        }
        kvmDeviceManager.removeDevice(device)
    }

    @objc private func showMainWindowAction() {
        showMainWindow()
    }

    /// The popover's New Window: one more console window, in front. Before any window has
    /// appeared there is nothing to open one with, so the app's window is shown instead.
    private func openNewWindow() {
        closePopover()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if registry.openWindow() == nil {
            showMainWindow()
        }
    }
    
    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
    
    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        
        if isConnected {
            var description = "Overlook - Connected"
            let color: NSColor
            switch health {
            case .good:
                color = .systemGreen
            case .slow:
                color = .systemOrange
                description += ", slow connection"
            case .lost:
                color = .systemRed
                description += ", connection lost"
            }
            if hasFirmwareUpdate {
                description += ", firmware update available"
            }
            button.image = Self.statusImage(description: description, color: color, withUpdateDot: hasFirmwareUpdate)
            button.contentTintColor = color
        } else {
            button.image = Self.statusImage(description: "Overlook - Disconnected", color: .labelColor, withUpdateDot: false)
            button.contentTintColor = .labelColor
        }
    }

    /// The status item's symbol, with an orange dot at its top right while a connected KVM has a
    /// firmware update on offer. An image with a dot cannot be a template (the dot would take the
    /// tint), so the symbol is drawn in the connection's colour itself.
    private static func statusImage(description: String, color: NSColor, withUpdateDot: Bool) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: "display.2", accessibilityDescription: description) else { return nil }
        guard withUpdateDot else { return symbol }
        let size = symbol.size
        let image = NSImage(size: size, flipped: false) { rect in
            color.set()
            symbol.draw(in: rect)
            rect.fill(using: .sourceAtop)
            let diameter = max(5, size.height * 0.4)
            let dot = NSRect(x: rect.maxX - diameter, y: rect.maxY - diameter, width: diameter, height: diameter)
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = description
        return image
    }
    
    func updateAvailableDevices(_ devices: [KVMDevice]) {
        availableDevices = devices
        
        Task { @MainActor in
            updateDeviceMenu()
        }
    }
    
    func cleanup() {
        statusItem = nil
        menu = nil
        popover = nil
        cancellables.removeAll()
        sessionCancellables.removeAll()
    }
}

// MARK: - Menu Bar View
struct MenuBarView: View {
    @ObservedObject var kvmDeviceManager: KVMDeviceManager
    /// Every window's session: a device is connected when any of them is connected to it.
    let registry: SessionRegistry
    /// Changes whenever a session connects or disconnects, which redraws the list.
    @ObservedObject var menuState: StatusMenuState
    /// The connected KVMs' pictures, which redraw their rows as they change.
    @ObservedObject var thumbnails: ScreenThumbnailStore

    /// Brings forward the window showing a device.
    let onShowSession: (ConsoleSession) -> Void
    /// Opens one more console window, as File › New Window does.
    let onNewWindow: () -> Void
    let onConnect: (KVMDevice) -> Void
    let onDisconnect: (ConsoleSession) -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Image(systemName: "display.2")
                    .font(.title2)
                Text("Overlook")
                    .font(.headline)
                Spacer()
            }
            .padding()
            
            Divider()
            
            // Device list
            ScrollView {
                LazyVStack(spacing: 8) {
                    if kvmDeviceManager.availableDevices.isEmpty {
                        Text("No devices found")
                            .foregroundColor(.secondary)
                            .padding()
                    } else {
                        ForEach(kvmDeviceManager.availableDevices) { device in
                            let connectedSession = registry.session(connectedTo: device)
                            // Connected, or still signing in: either way it has a window.
                            let windowSession = registry.session(showing: device)
                            MenuBarDeviceRow(
                                device: device,
                                isConnected: connectedSession != nil,
                                hasWindow: windowSession != nil,
                                firmwareUpdate: connectedSession?.connection.firmware.flatMap { $0.isUpdateAvailable ? $0.latest : nil },
                                thumbnail: connectedSession == nil ? nil : thumbnails.display(for: device),
                                onShow: {
                                    if let windowSession { onShowSession(windowSession) }
                                },
                                onConnect: {
                                    onConnect(device)
                                },
                                onDisconnect: {
                                    if let connectedSession { onDisconnect(connectedSession) }
                                }
                            )
                        }
                    }
                }
                .padding()
            }
            
            Divider()
            
            // Actions
            HStack {
                Button("New Window") {
                    onNewWindow()
                }
                .buttonStyle(.bordered)
                
                Spacer()
                
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .frame(width: 340, height: 400)
    }
}

/// One KVM in the menu-bar popover: its name and address, a firmware update when one is on
/// offer, Show (only while a window shows it) and Connect or Disconnect. A connected KVM has a
/// picture of its screen on the left, with its name, address, the picture's age and the buttons
/// beside it. Forgetting or removing a device is in the window's Connections panel.
struct MenuBarDeviceRow: View {
    let device: KVMDevice

    let isConnected: Bool
    /// A window shows this device, or is signing in to it.
    let hasWindow: Bool
    /// The version on offer while the connected KVM has a firmware update; nil otherwise.
    let firmwareUpdate: String?
    /// The connected KVM's picture; nil for a KVM that is not connected.
    let thumbnail: ScreenThumbnailDisplay?
    let onShow: () -> Void
    let onConnect: () -> Void
    let onDisconnect: () -> Void

    static let thumbnailSize = CGSize(width: 96, height: 60)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let thumbnail {
                // The picture on the left; the buttons go under the name so the row stays as
                // wide as the popover.
                HStack(alignment: .top, spacing: 10) {
                    ScreenThumbnailView(display: thumbnail, size: Self.thumbnailSize)

                    VStack(alignment: .leading, spacing: 2) {
                        names

                        HStack {
                            buttons
                        }
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack {
                    names
                        .layoutPriority(1)

                    Spacer(minLength: 8)

                    buttons
                }
            }

            // Under the row, across its width, so it reads on one line.
            if let firmwareUpdate {
                Label("Update available: \(firmwareUpdate)", systemImage: "circle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .labelStyle(FirmwareDotLabelStyle())
                    .lineLimit(1)
                    .help("Install it from the KVM panel's System section")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(6)
    }

    private var names: some View {
        VStack(alignment: .leading) {
            Text(device.displayName)
                .font(.subheadline)
                .fontWeight(.medium)
                .lineLimit(1)

            Text(device.address.labelWithTag)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button("Show", action: onShow)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!hasWindow)
            .help(hasWindow ? "Bring this KVM's window forward" : "No window is open for this KVM")

        Button(isConnected ? "Disconnect" : "Connect") {
            if isConnected {
                onDisconnect()
            } else {
                onConnect()
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

/// A small dot before the text, for the popover's "Update available" line.
private struct FirmwareDotLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 6))
            configuration.title
        }
    }
}
