import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The Files panel: the KVM's storage. Upload files to it (Upload… or a drop on the panel),
/// have the KVM download one from the web (Download from URL…), download them to ~/Downloads,
/// delete them, mount a disk image on the target, share the whole
/// storage with the target as a USB drive, and erase it.
///
/// What it shows comes from `KVMFilesModel`, the session's, so a transfer carries on with the
/// panel closed.
struct KVMFilesPanel: View {
    @EnvironmentObject private var connection: SessionConnection
    @EnvironmentObject private var windowState: ConsoleWindowState
    @ObservedObject var files: KVMFilesModel

    @Binding var isPresented: Bool

    @State private var isDropTargeted = false
    @State private var fileToDelete: KVMStorageFile?
    @State private var isConfirmingErase = false
    @State private var isShowingURLDownload = false
    /// What the Download from URL sheet asked for, started once the sheet is gone so the eject
    /// reminder can be a sheet of its own.
    @State private var urlDownload: KVMURLDownloadRequest?

    private static let panelBackground = Color(NSColor.windowBackgroundColor)
    /// How often the storage is read again while the panel is open and nothing is moving.
    private static let refreshInterval: Duration = .seconds(3)

    private var state: KVMStorageState? { files.state }
    private var deviceName: String { connection.connectedDevice?.displayName ?? "the KVM" }

    /// Changing files is out while the storage is shared (the KVM has unmounted it), while kvmd
    /// is moving a file, or while an operation is under way.
    private var canChangeFiles: Bool {
        guard let state, state.hasStorage, state.isEnabled else { return false }
        return !state.isShared && !files.isTransferring && files.busy == nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let loadError = files.loadError, state == nil {
                        notice(systemImage: "exclamationmark.triangle", "Couldn't read the KVM's storage: \(loadError)")
                    } else if let state {
                        if !state.isEnabled {
                            storageOff
                        } else if !state.hasStorage {
                            notice(systemImage: "externaldrive.badge.xmark", "The KVM's storage isn't available.")
                        } else {
                            usage(state)
                            sharing(state)
                            if let mounted = state.mountedImage, let drive = state.drive {
                                mountedImage(mounted, mode: KVMMountMode(drive: drive))
                            }
                            if !files.transfers.isEmpty {
                                transfersSection
                            }
                            fileList(state)
                        }
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Reading the KVM's storage…").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 20)
                    }
                }
                .padding()
            }

            if let message = files.message {
                Divider()
                HStack(alignment: .top, spacing: 8) {
                    Text(message)
                        .foregroundColor(.red)
                        .font(.caption)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Dismiss") { files.message = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
            }

            if let state, state.hasStorage, state.isEnabled {
                Divider()
                HStack {
                    Button("Erase Storage…", role: .destructive) {
                        isConfirmingErase = true
                    }
                    .disabled(!canChangeFiles || state.mountedImage != nil)
                    .help(state.mountedImage != nil ? "Eject the mounted image first" : "Erase every file on the KVM's storage")
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
            }
        }
        .background(Self.panelBackground)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard canUpload else { return false }
            Self.loadFileURLs(providers) { urls in files.upload(urls) }
            return true
        }
        .overlay {
            if isDropTargeted && canUpload {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .background(Color.accentColor.opacity(0.08))
                    .overlay {
                        Label("Upload to \(deviceName)", systemImage: "square.and.arrow.down")
                            .font(.headline)
                            .padding(10)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .task(id: connection.connectedDevice?.id ?? "none") {
            while !Task.isCancelled {
                if !files.isTransferring && files.busy == nil {
                    await files.refresh()
                }
                try? await Task.sleep(for: Self.refreshInterval)
            }
        }
        .confirmationDialog(
            "Delete “\(fileToDelete?.name ?? "")” from \(deviceName)?",
            isPresented: Binding(get: { fileToDelete != nil }, set: { if !$0 { fileToDelete = nil } }),
            titleVisibility: .visible,
            presenting: fileToDelete
        ) { file in
            Button("Delete", role: .destructive) {
                Task { await files.delete(file) }
            }
        } message: { _ in
            Text("It's removed from the KVM's storage. This can't be undone.")
        }
        .confirmationDialog(
            "Erase the storage on \(deviceName)?",
            isPresented: $isConfirmingErase,
            titleVisibility: .visible
        ) {
            Button("Erase", role: .destructive) {
                Task { await files.erase() }
            }
        } message: {
            Text("Every file on it is deleted, and the storage is formatted again (exFAT). This can't be undone.")
        }
        .sheet(isPresented: $isShowingURLDownload, onDismiss: startURLDownload) {
            KVMURLDownloadSheet(
                deviceName: deviceName,
                blockedReason: state?.isShared == true ? KVMVideoDrop.sharedMessage : nil,
                canMount: files.functions?.isOff(.imageDrive) != true,
                onDownload: { urlDownload = $0 }
            )
        }
    }

    /// Queues what the Download from URL sheet asked for. Mounting it in place of a mounted image
    /// gets the eject reminder first, as Mount does.
    private func startURLDownload() {
        guard let request = urlDownload else { return }
        urlDownload = nil
        let go = { files.kvmDownload(request.url, as: request.name, insecure: request.insecure, mountingAs: request.mountMode) }
        if request.mountMode != nil, let mounted = state?.mountedImage {
            remindToEject(.image(mounted), then: go)
        } else {
            go()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Files")
                    .font(.headline)
                Text("On \(deviceName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if files.busy != nil {
                ProgressView().controlSize(.small)
            }
            Button(action: { withAnimation(.easeInOut(duration: 0.2)) { isPresented = false } }) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .padding()
    }

    // MARK: - Sections

    private var storageOff: some View {
        VStack(alignment: .leading, spacing: 8) {
            notice(systemImage: "externaldrive.badge.xmark", "File storage is turned off on \(deviceName).")
            Button("Turn On") {
                Task { await files.turnOn(nil) }
            }
            .disabled(files.busy != nil)
        }
    }

    private func usage(_ state: KVMStorageState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let size = state.size, size > 0, let used = state.used, let free = state.free {
                ProgressView(value: Double(used), total: Double(size))
                    .tint(Double(free) / Double(size) < 0.1 ? .orange : .accentColor)
                Text("\(KVMFilesModel.bytes(used)) used of \(KVMFilesModel.bytes(size)) · \(KVMFilesModel.bytes(free)) free")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sharing(_ state: KVMStorageState) -> some View {
        let functionOff = files.functions?.isOff(.storageDrive) == true
        let blockedBy = state.mountedImage
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(
                get: { state.isShared || files.busy == .sharing },
                set: { shared in
                    if shared {
                        Task { await files.setShared(true) }
                    } else {
                        remindToEject(.sharing) { Task { await files.setShared(false) } }
                    }
                }
            )) {
                Text("Share with the target as a USB drive")
            }
            .toggleStyle(.switch)
            .disabled(functionOff || files.busy != nil || files.isTransferring || (!state.isShared && blockedBy != nil))

            Group {
                if functionOff && !state.isShared {
                    Text("The KVM's USB storage drive is turned off. Turning it on reconnects the target's keyboard and mouse for a moment.")
                } else if state.isShared {
                    Text("The target has the storage as a USB drive. Eject it on the target before you turn this off. Files can't be changed here while it's shared.")
                } else if let blockedBy {
                    Text("Eject \(blockedBy) first.")
                } else {
                    Text("The target sees the KVM's storage as a USB drive, and can read and write its files.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if functionOff && !state.isShared {
                Button("Turn On USB Storage Drive") {
                    Task { await files.turnOn(.storageDrive) }
                }
                .disabled(files.busy != nil)
            }
        }
    }

    private func mountedImage(_ name: String, mode: KVMMountMode) -> some View {
        HStack(spacing: 8) {
            Image(systemName: mode == .cdrom ? "opticaldisc" : "externaldrive")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Mounted on the target")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(name) \(mode.phrase)")
                    .lineLimit(2)
            }
            Spacer()
            Button("Eject") {
                remindToEject(.image(name)) { Task { await files.eject() } }
            }
            .disabled(files.busy != nil || files.isTransferring)
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var transfersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Transfers")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if files.transfers.contains(where: { !$0.isActive }) {
                    Button("Clear") { files.clearFinished() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
            ForEach(files.transfers) { transfer in
                KVMFileTransferRow(transfer: transfer, onCancel: { files.cancel(transfer.id) })
            }
        }
    }

    private var canUpload: Bool {
        guard let state, state.hasStorage, state.isEnabled else { return false }
        return !state.isShared
    }

    private func fileList(_ state: KVMStorageState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Files")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    chooseFilesToUpload()
                } label: {
                    Label("Upload…", systemImage: "square.and.arrow.up")
                }
                .disabled(!canUpload)
                .help("Upload files to \(deviceName); you can also drop them on this panel")
                Button {
                    isShowingURLDownload = true
                } label: {
                    Label("Download from URL…", systemImage: "link")
                }
                .disabled(!canUpload)
                .help(state.isShared ? KVMVideoDrop.sharedMessage : "Have \(deviceName) download a file from the web into its storage")
            }

            if state.isShared {
                notice(systemImage: "cable.connector", "The files are on the target while the storage is shared.")
            } else if state.files.isEmpty {
                Text("No files. Drop files here, or click Upload….")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
                    .background(RoundedRectangle(cornerRadius: 8).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(.tertiary))
            } else {
                VStack(spacing: 0) {
                    ForEach(state.files) { file in
                        KVMStorageFileRow(
                            file: file,
                            isMounted: state.mountedImage == file.name,
                            isBusy: isBusy(with: file),
                            canChange: canChangeFiles,
                            canMount: canChangeFiles && files.functions?.isOff(.imageDrive) != true,
                            onDownload: { files.download(file) },
                            onDelete: { fileToDelete = file },
                            onMount: { mode in mount(file, as: mode, replacing: state.mountedImage) }
                        )
                        if file != state.files.last {
                            Divider()
                        }
                    }
                }
                if files.functions?.isOff(.imageDrive) == true, state.files.contains(where: \.isDiskImage) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Mounting images needs the KVM's USB CD-ROM drive, which is turned off. Turning it on reconnects the target's keyboard and mouse for a moment.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Turn On USB CD-ROM Drive") {
                            Task { await files.turnOn(.imageDrive) }
                        }
                        .disabled(files.busy != nil)
                    }
                }
            }
        }
    }

    private func isBusy(with file: KVMStorageFile) -> Bool {
        switch files.busy {
        case .mounting(let name), .deleting(let name): return name == file.name
        default: return false
        }
    }

    private func notice(systemImage: String, _ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
        }
        .foregroundStyle(.secondary)
    }

    // MARK: - Unplugging

    /// Mounting another image ejects the one mounted, so it gets the reminder too.
    private func mount(_ file: KVMStorageFile, as mode: KVMMountMode, replacing mounted: String?) {
        let go: () -> Void = { Task { await files.mount(file, as: mode) } }
        if let mounted {
            remindToEject(.image(mounted), then: go)
        } else {
            go()
        }
    }

    private func remindToEject(_ reminder: KVMEjectReminder, then proceed: @escaping () -> Void) {
        Self.remindToEject(reminder, in: windowState.window, then: proceed)
    }

    /// Asks the operator to eject the drive on the target before Overlook unplugs it, then runs
    /// `proceed` if they go ahead. Skipped once they've ticked "Never show me this again". A drop
    /// on the video that uploads an image to mount in place of the mounted one asks it too.
    @MainActor
    static func remindToEject(_ reminder: KVMEjectReminder, in window: NSWindow?, then proceed: @escaping () -> Void) {
        let defaults = AppEnvironment.defaults
        guard KVMEjectReminder.isWanted(in: defaults) else {
            proceed()
            return
        }
        let alert = NSAlert()
        alert.messageText = reminder.messageText
        alert.informativeText = reminder.informativeText
        alert.addButton(withTitle: reminder.confirmTitle)
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = KVMEjectReminder.suppressionTitle

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            let goAhead = response == .alertFirstButtonReturn
            // Kept only with the go-ahead: ticking it and then cancelling would otherwise
            // turn the reminder off for an unplug that never happened.
            if goAhead, alert.suppressionButton?.state == .on {
                KVMEjectReminder.turnOff(in: defaults)
            }
            if goAhead { proceed() }
        }
        if let window, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }

    // MARK: - Choosing files

    private func chooseFilesToUpload() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Upload"
        panel.message = "Choose files to upload to \(deviceName)."
        guard panel.runModal() == .OK else { return }
        files.upload(panel.urls)
    }

    /// The file URLs in a drop, delivered together on the main actor.
    static func loadFileURLs(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [(Int, URL)] = []
        for (index, provider) in providers.enumerated() where provider.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL {
                    lock.withLock { urls.append((index, url)) }
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let ordered = lock.withLock { urls.sorted { $0.0 < $1.0 }.map(\.1) }
            MainActor.assumeIsolated { completion(ordered) }
        }
    }
}

/// One file in the KVM's storage: its name, size and date, and what can be done with it.
struct KVMStorageFileRow: View {
    let file: KVMStorageFile
    let isMounted: Bool
    let isBusy: Bool
    let canChange: Bool
    let canMount: Bool
    let onDownload: () -> Void
    let onDelete: () -> Void
    let onMount: (KVMMountMode) -> Void

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: file.isDiskImage ? "opticaldisc" : "doc")
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                    .lineLimit(2)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    Text(KVMFilesModel.bytes(file.size))
                    if let modified = file.modified {
                        Text("·")
                        Text(Self.dateFormatter.string(from: modified))
                    }
                    if isMounted {
                        Text("· Mounted").foregroundStyle(Color.accentColor)
                    } else if !file.isComplete {
                        Text("· Incomplete").foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)

            if isBusy {
                ProgressView().controlSize(.small)
            }

            if file.isDiskImage && !isMounted {
                Menu {
                    ForEach(KVMMountMode.allCases) { mode in
                        Button(mode.menuTitle) { onMount(mode) }
                    }
                } label: {
                    Text("Mount")
                } primaryAction: {
                    onMount(file.defaultMount)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(!canMount || !file.isComplete)
                .help(file.defaultMount == .cdrom ? "Mount on the target as a CD/DVD" : "Mount on the target as a USB stick")
            }

            Button(action: onDownload) {
                Image(systemName: "arrow.down.circle")
            }
            .buttonStyle(.borderless)
            .disabled(!file.isComplete)
            .help("Download to your Downloads folder")

            Button(action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(!canChange || isMounted || !file.isRemovable)
            .help(isMounted ? "Eject it before deleting it" : "Delete from the KVM")
        }
        .padding(.vertical, 6)
    }
}

/// An upload or download: its progress, its speed, and a way to stop it.
struct KVMFileTransferRow: View {
    let transfer: KVMFileTransfer
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: transfer.isUpload ? "arrow.up.circle" : transfer.isKVMDownload ? "globe" : "arrow.down.circle")
                    .foregroundStyle(.secondary)
                Text(transfer.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if case .saved(let url) = transfer.status {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
                }
                Button(action: onCancel) {
                    Image(systemName: transfer.isActive ? "xmark.circle.fill" : "xmark")
                }
                .buttonStyle(.borderless)
                .help(transfer.isActive ? "Stop" : "Dismiss")
            }

            switch transfer.status {
            case .waiting:
                Text("Waiting")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .running:
                if let fraction = transfer.fraction {
                    ProgressView(value: fraction)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(progressLine(now: context.date))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                } else {
                    // The size isn't known yet: a KVM download before the KVM has started.
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("\(KVMFilesModel.bytes(transfer.done)) so far")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            case .saved(let url):
                Text("Saved to \(url.deletingLastPathComponent().lastPathComponent) as \(url.lastPathComponent)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .failed(let reason):
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
    }

    private func progressLine(now: Date) -> String {
        var line = "\(KVMFilesModel.bytes(transfer.done)) of \(KVMFilesModel.bytes(transfer.total))"
        if let rate = transfer.rate(now: now) {
            line += " · \(KVMFilesModel.bytes(Int64(rate)))/s"
            if transfer.total > transfer.done, rate > 0 {
                let remaining = Double(transfer.total - transfer.done) / rate
                if let left = Self.remainingFormatter.string(from: remaining) {
                    line += " · \(left) left"
                }
            }
        }
        return line
    }

    private static let remainingFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.maximumUnitCount = 2
        return formatter
    }()
}

/// The toolbar's Files button: an external-drive icon, with a dot while a transfer is moving so
/// it shows with the panel closed.
struct KVMFilesToolbarIcon: View {
    @EnvironmentObject private var files: KVMFilesModel

    var body: some View {
        Image(systemName: "externaldrive")
            .consoleControlIcon()
            .overlay(alignment: .topTrailing) {
                if files.transfers.contains(where: { $0.status == .running }) {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 7, height: 7)
                        .offset(x: 2, y: -1)
                        .accessibilityLabel("A file transfer is running")
                }
            }
    }
}

// MARK: - Dropping files on the video

/// Files dropped on a console window's video go to the KVM's storage, as a drop on the Files
/// panel does: drop areas over the video while files are dragged over it, and the upload (and
/// mount) on the drop. Nothing is typed or sent to the target, so it works in view only too.
///
/// SwiftUI's drop on the video's container rather than the video view's own AppKit one: the
/// video view registers for no drags, so a drag from another app comes here, and its mouse
/// handling, the OCR and box-drawing layers and view only's window drag, which see only this
/// app's mouse events, carry on as before.
struct VideoFileDrop: ViewModifier {
    @EnvironmentObject private var connection: SessionConnection
    @EnvironmentObject private var files: KVMFilesModel
    @EnvironmentObject private var windowState: ConsoleWindowState

    /// The video's width, which the drop areas share.
    let width: CGFloat

    /// Files dragged over the video, and the drop area under the pointer.
    @State private var draggedFiles: [KVMDraggedFile]?
    @State private var highlighted: Int?

    func body(content: Content) -> some View {
        content
            .overlay {
                if let draggedFiles {
                    VideoFileDropOverlay(drop: drop(for: draggedFiles), files: draggedFiles, highlighted: highlighted)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], delegate: VideoFileDropDelegate(
                files: $draggedFiles,
                highlighted: $highlighted,
                width: width,
                offer: { drop(for: $0) },
                onEnter: {
                    // Read again, so sharing turned on or off since shows. A transfer under way
                    // holds the storage, and the state read before it stands.
                    if !files.isTransferring && files.busy == nil {
                        Task { await files.refresh() }
                    }
                },
                onDrop: { area, providers in upload(providers, as: area) }
            ))
    }

    private func drop(for dragged: [KVMDraggedFile]) -> KVMVideoDrop {
        KVMVideoDrop.offer(
            for: dragged,
            isConnected: connection.glkvmClient != nil,
            state: files.state,
            functions: files.functions
        )
    }

    /// Uploads the dropped files as the panel does, the first mounted once it is up for "Upload
    /// and mount". Mounting in place of a mounted image gets the panel's eject reminder first, as
    /// its Mount does.
    private func upload(_ providers: [NSItemProvider], as area: KVMVideoDrop.Area) {
        let model = files
        let window = windowState.window
        KVMFilesPanel.loadFileURLs(providers) { urls in
            guard !urls.isEmpty else { return }
            let upload = { model.upload(urls, mountingFirstAs: area.mountMode) }
            if area.mountMode != nil, let mounted = model.state?.mountedImage {
                KVMFilesPanel.remindToEject(.image(mounted), in: window, then: upload)
            } else {
                upload()
            }
        }
    }
}

/// The drop areas over the video while files are dragged over it (`KVMVideoDrop`). Only drawn:
/// the drag itself is `VideoFileDropDelegate`'s.
struct VideoFileDropOverlay: View {
    let drop: KVMVideoDrop
    let files: [KVMDraggedFile]
    /// The area under the pointer.
    let highlighted: Int?

    var body: some View {
        switch drop {
        case .hidden:
            EmptyView()
        case .refused(let message):
            area(systemImage: "nosign", title: message, detail: nil, isHighlighted: false)
                .padding(16)
        case .areas(let areas):
            HStack(spacing: 12) {
                ForEach(Array(areas.enumerated()), id: \.offset) { index, area in
                    self.area(
                        systemImage: area.systemImage,
                        title: area.title,
                        detail: KVMVideoDrop.summary(of: files),
                        isHighlighted: index == highlighted
                    )
                }
            }
            .padding(16)
        }
    }

    private func area(systemImage: String, title: String, detail: String?, isHighlighted: Bool) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 34))
            Text(title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isHighlighted ? Color.accentColor.opacity(0.45) : Color.black.opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isHighlighted ? Color.accentColor : Color.white.opacity(0.6),
                    style: StrokeStyle(lineWidth: isHighlighted ? 3 : 1.5, dash: isHighlighted ? [] : [6, 4])
                )
        )
    }
}

/// Files dragged over the video: what they are, which drop area the pointer is over, and the
/// drop. The drag's pasteboard is read as the files come in, since their names, sizes and kinds
/// decide the areas before anything is dropped. Nothing here reaches the target.
struct VideoFileDropDelegate: DropDelegate {
    /// The files being dragged over the video; nil while none are.
    @Binding var files: [KVMDraggedFile]?
    @Binding var highlighted: Int?
    /// The video's width, which the areas share.
    let width: CGFloat
    /// The areas for these files as things stand.
    let offer: ([KVMDraggedFile]) -> KVMVideoDrop
    /// Files came over the video.
    let onEnter: () -> Void
    let onDrop: (KVMVideoDrop.Area, [NSItemProvider]) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        let dragged = Self.draggedFiles()
        files = dragged
        onEnter()
        highlight(info, files: dragged)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: highlight(info, files: files) == nil ? .forbidden : .copy)
    }

    func dropExited(info: DropInfo) {
        files = nil
        highlighted = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let dragged = files
        let index = highlight(info, files: dragged)
        files = nil
        highlighted = nil
        guard let dragged, let index, case .areas(let areas) = offer(dragged) else { return false }
        onDrop(areas[index], info.itemProviders(for: [.fileURL]))
        return true
    }

    /// Highlights the area under the pointer and returns it; nil when there is nothing to drop on.
    @discardableResult
    private func highlight(_ info: DropInfo, files: [KVMDraggedFile]?) -> Int? {
        guard let files, case .areas(let areas) = offer(files) else {
            if highlighted != nil { highlighted = nil }
            return nil
        }
        let index = KVMVideoDrop.areaIndex(atX: info.location.x, width: width, count: areas.count)
        if highlighted != index { highlighted = index }
        return index
    }

    /// The files on the drag's pasteboard, which can be read while the drag is under way.
    static func draggedFiles() -> [KVMDraggedFile] {
        let objects = NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (objects as? [URL] ?? []).map(KVMDraggedFile.init(url:))
    }
}

// MARK: - Download from URL

/// What Download from URL… asked for.
struct KVMURLDownloadRequest: Equatable {
    var url: URL
    var name: String
    /// Accept a server certificate the KVM doesn't trust (`insecure`).
    var insecure: Bool
    var mountMode: KVMMountMode?
}

/// The Download from URL… sheet: the KVM downloads a file from the web into its storage. The
/// name follows the URL until the operator types one of their own.
struct KVMURLDownloadSheet: View {
    let deviceName: String
    /// Why nothing can be downloaded now (the storage is shared with the target).
    let blockedReason: String?
    /// Whether an image can be mounted: the KVM's USB CD-ROM drive isn't off.
    let canMount: Bool
    let onDownload: (KVMURLDownloadRequest) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    @State private var isNameEdited = false
    @State private var mountsWhenDone = false
    @State private var allowsUntrustedServer = false

    private var url: URL? { KVMFileNames.remoteURL(from: address) }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// How the file would be mounted, as Mount does it for its extension; nil for a file that
    /// isn't a disk image.
    private var mountMode: KVMMountMode? {
        KVMStorageFile.isDiskImage(name: trimmedName) ? KVMStorageFile.defaultMount(forName: trimmedName) : nil
    }

    private var canDownload: Bool {
        url != nil && !trimmedName.isEmpty && blockedReason == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Download to \(deviceName)'s storage")
                .font(.headline)
            Text("The KVM downloads the file itself; nothing passes through this Mac.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Form {
                TextField("URL", text: $address, prompt: Text("https://"))
                TextField("Save as", text: Binding(
                    get: { name },
                    set: { typed in
                        name = typed
                        isNameEdited = typed != KVMFileNames.remoteName(for: address)
                    }
                ))
            }
            .onChange(of: address) { _, typed in
                if !isNameEdited {
                    name = KVMFileNames.remoteName(for: typed)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $mountsWhenDone) {
                    Text("Mount it when it's done") + Text(mountMode.map { " \($0.phrase)" } ?? "").foregroundColor(.secondary)
                }
                .disabled(mountMode == nil || !canMount)
                Toggle("Allow a server whose certificate isn't trusted", isOn: $allowsUntrustedServer)
            }
            .toggleStyle(.checkbox)

            if let blockedReason {
                Text(blockedReason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Download") {
                    guard let url, canDownload else { return }
                    onDownload(KVMURLDownloadRequest(
                        url: url,
                        name: trimmedName,
                        insecure: allowsUntrustedServer,
                        mountMode: mountsWhenDone && canMount ? mountMode : nil
                    ))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canDownload)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
