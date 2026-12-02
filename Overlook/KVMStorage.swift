import Foundation
import Combine

/// The KVM's file storage as `GET api/msd` reports it (kvmd's otg MSD plugin), read leniently:
/// a field the firmware leaves out reads as missing rather than failing the whole reply.
///
/// The same storage is used two ways. Its files can be uploaded, downloaded, deleted, and one
/// disk image at a time mounted on the target (`drive`). Or the whole storage can be plugged
/// into the target as a USB drive (`drive_partition`), and while it is, the KVM has unmounted it
/// and cannot touch the files.
struct KVMStorageState: Equatable {
    /// The storage feature is switched on in the KVM's software (`enabled`).
    var isEnabled: Bool
    /// kvmd is in the middle of an operation on the storage (`busy`): an upload, a download, a
    /// mount. Others are refused until it finishes.
    var isBusy: Bool
    /// The storage is present (`storage` is not null).
    var hasStorage: Bool
    var files: [KVMStorageFile]
    /// The storage's size and free space in bytes (`storage.parts[""]`).
    var size: Int64?
    var free: Int64?
    /// An upload or download kvmd has under way, whichever client started it.
    var uploading: Transfer?
    var downloading: Transfer?
    /// The image drive: which image is chosen, and whether it is plugged into the target.
    var drive: Drive?
    /// The whole storage is plugged into the target as a USB drive (`drive_partition.connected`).
    var isShared: Bool

    struct Transfer: Equatable {
        var name: String
        var size: Int64
        var done: Int64
    }

    struct Drive: Equatable {
        var imageName: String?
        var isConnected: Bool
        var isCDROM: Bool
        var isWritable: Bool
    }

    /// The image the target has plugged in, if any.
    var mountedImage: String? {
        guard let drive, drive.isConnected else { return nil }
        return drive.imageName
    }

    var used: Int64? {
        guard let size, let free else { return nil }
        return max(size - free, 0)
    }

    init(
        isEnabled: Bool = true,
        isBusy: Bool = false,
        hasStorage: Bool = true,
        files: [KVMStorageFile] = [],
        size: Int64? = nil,
        free: Int64? = nil,
        uploading: Transfer? = nil,
        downloading: Transfer? = nil,
        drive: Drive? = nil,
        isShared: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.isBusy = isBusy
        self.hasStorage = hasStorage
        self.files = files
        self.size = size
        self.free = free
        self.uploading = uploading
        self.downloading = downloading
        self.drive = drive
        self.isShared = isShared
    }

    init(_ json: JSONValue) {
        isEnabled = json["enabled"]?.boolValue ?? true
        isBusy = json["busy"]?.boolValue ?? false

        let storage = json["storage"]
        hasStorage = storage.map { !$0.isNull } ?? false

        var files: [KVMStorageFile] = []
        if case .object(let images)? = storage?["images"] {
            for (name, image) in images {
                files.append(KVMStorageFile(
                    name: name,
                    size: Int64(image["size"]?.intValue ?? 0),
                    modified: image["mod_ts"]?.doubleValue.map { Date(timeIntervalSince1970: $0) },
                    isComplete: image["complete"]?.boolValue ?? true,
                    isRemovable: image["removable"]?.boolValue ?? true
                ))
            }
        }
        self.files = files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        // The storage's own part is the one named "" (kvmd's `parts`).
        let part = storage?["parts"]?[""]
        size = (part?["size"]?.intValue).map(Int64.init)
        free = (part?["free"]?.intValue).map(Int64.init)

        uploading = Self.transfer(storage?["uploading"], doneKey: "written")
        // kvmd spells it "readed".
        downloading = Self.transfer(storage?["downloading"], doneKey: "readed")

        if let drive = json["drive"], case .object = drive {
            self.drive = Drive(
                imageName: drive["image"]?["name"]?.stringValue,
                isConnected: drive["connected"]?.boolValue ?? false,
                isCDROM: drive["cdrom"]?.boolValue ?? false,
                isWritable: drive["rw"]?.boolValue ?? false
            )
        } else {
            drive = nil
        }
        isShared = json["drive_partition"]?["connected"]?.boolValue ?? false
    }

    private static func transfer(_ json: JSONValue?, doneKey: String) -> Transfer? {
        guard let json, let name = json["name"]?.stringValue else { return nil }
        return Transfer(
            name: name,
            size: Int64(json["size"]?.intValue ?? 0),
            done: Int64(json[doneKey]?.intValue ?? 0)
        )
    }
}

/// One file in the KVM's storage. Its name is relative to the storage, and can include folders
/// ("isos/debian.iso") when the target put it there while the storage was shared.
struct KVMStorageFile: Equatable, Identifiable {
    var name: String
    var size: Int64
    var modified: Date?
    /// False while it is being written, or when an upload stopped partway.
    var isComplete: Bool = true
    var isRemovable: Bool = true

    var id: String { name }

    /// The extension, lowercased.
    var fileExtension: String { (name as NSString).pathExtension.lowercased() }

    /// A disk image the target can be given as a CD/DVD or a USB stick.
    var isDiskImage: Bool { Self.diskImageExtensions.contains(fileExtension) }

    static let diskImageExtensions: Set<String> = ["iso", "img", "bin", "raw"]

    /// How it is mounted when the operator just picks Mount: an .iso as a CD/DVD, anything else
    /// as a USB stick.
    var defaultMount: KVMMountMode { Self.defaultMount(forName: name) }

    /// Whether a file called `name` is a disk image (`isDiskImage`), before it is on the KVM.
    static func isDiskImage(name: String) -> Bool {
        diskImageExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// `defaultMount` for a file called `name`, before it is on the KVM.
    static func defaultMount(forName name: String) -> KVMMountMode {
        (name as NSString).pathExtension.lowercased() == "iso" ? .cdrom : .usbStick
    }
}

/// How a disk image is plugged into the target.
enum KVMMountMode: String, CaseIterable, Identifiable {
    case cdrom
    case usbStick
    case writableUSBStick

    var id: String { rawValue }

    var menuTitle: String {
        switch self {
        case .cdrom: return "Mount as CD/DVD"
        case .usbStick: return "Mount as USB Stick"
        case .writableUSBStick: return "Mount as Writable USB Stick"
        }
    }

    /// For the mounted-image line: "as a CD/DVD".
    var phrase: String {
        switch self {
        case .cdrom: return "as a CD/DVD"
        case .usbStick: return "as a read-only USB stick"
        case .writableUSBStick: return "as a writable USB stick"
        }
    }

    init(drive: KVMStorageState.Drive) {
        if drive.isCDROM {
            self = .cdrom
        } else {
            self = drive.isWritable ? .writableUSBStick : .usbStick
        }
    }
}

/// The reminder before Overlook unplugs a drive from the target: turning sharing off, or ejecting
/// a mounted image (Eject, or mounting another image in its place). Unplugged while the target
/// still has it open, a drive can lose what the target was writing to it. It can be turned off
/// with its "Never show me this again" checkbox.
enum KVMEjectReminder: Equatable {
    case sharing
    case image(String)

    static let skipKey = "overlook.files.skipEjectReminder"

    /// Whether to show it, or whether the operator has turned it off.
    static func isWanted(in defaults: UserDefaults) -> Bool {
        !defaults.bool(forKey: skipKey)
    }

    static func turnOff(in defaults: UserDefaults) {
        defaults.set(true, forKey: skipKey)
    }

    var messageText: String {
        switch self {
        case .sharing: return "Eject the drive on the target first"
        case .image(let name): return "Eject \(name) on the target first"
        }
    }

    var informativeText: String {
        let why: String
        switch self {
        case .sharing:
            why = "Turning off sharing unplugs the KVM's storage from the target. Data may be lost or damaged if the target still has the drive mounted."
        case .image:
            why = "This unplugs the image from the target. If the target is still using it, what it was reading or writing can be cut off."
        }
        return why + "\n\n" + Self.howToEject
    }

    /// How to eject a drive on each kind of target.
    static let howToEject = """
        Eject it on the target first:
        • Linux: Unmount the drive
        • Mac: Eject it in the Finder
        • Windows: Use Safely Remove Hardware from the taskbar
        """

    /// The button that goes ahead.
    var confirmTitle: String {
        switch self {
        case .sharing: return "Turn Off Sharing"
        case .image: return "Eject"
        }
    }

    static let suppressionTitle = "Never show me this again"
}

/// Which of the KVM's USB functions toward the target are on (`api/system/otg_functions`).
/// Nil for one the KVM did not report, such as on firmware without that call: then nothing is
/// held back on its account, and the KVM's own refusal says what is wrong.
struct KVMUSBFunctions: Equatable {
    /// The image drive (`start_cdrom`, mass_storage.0): needed to mount an image.
    var imageDrive: Bool?
    /// The storage drive (`start_flash`, mass_storage.1): needed to share the storage.
    var storageDrive: Bool?

    enum Function: String {
        case imageDrive = "start_cdrom"
        case storageDrive = "start_flash"
    }

    static let unknown = KVMUSBFunctions(imageDrive: nil, storageDrive: nil)

    init(imageDrive: Bool?, storageDrive: Bool?) {
        self.imageDrive = imageDrive
        self.storageDrive = storageDrive
    }

    init(_ json: JSONValue) {
        imageDrive = json[Function.imageDrive.rawValue]?.boolValue
        storageDrive = json[Function.storageDrive.rawValue]?.boolValue
    }

    func isOff(_ function: Function) -> Bool {
        switch function {
        case .imageDrive: return imageDrive == false
        case .storageDrive: return storageDrive == false
        }
    }
}

/// File names going to and coming from the KVM.
enum KVMFileNames {
    /// The name a local file is uploaded as. kvmd refuses a name that starts with a dot or is
    /// "lost+found" (`valid_printable_filename`), so those get a leading underscore.
    static func uploadName(for url: URL) -> String {
        safeName(url.lastPathComponent)
    }

    /// `name` as kvmd takes it for a file in its storage (see `uploadName`).
    static func safeName(_ name: String) -> String {
        var name = name.replacingOccurrences(of: "/", with: "_")
        if name.hasPrefix(".") { name = "_" + name.drop { $0 == "." } }
        if name == "lost+found" || name.isEmpty { name = "_" + name }
        return name
    }

    /// The URL typed in `text` if the KVM can download from it: http or https, with a host.
    /// kvmd takes the scheme in lowercase only.
    static func remoteURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }
        components.scheme = scheme
        return components.url
    }

    /// The name a file the KVM downloads from `text` is saved as unless the operator types
    /// another: the URL's last path component, percent-decoded. Empty when it has none.
    static func remoteName(for text: String) -> String {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host != nil else {
            return ""
        }
        let last = components.percentEncodedPath.split(separator: "/").last.map(String.init) ?? ""
        return last.removingPercentEncoding ?? last
    }

    /// The name of a downloaded file: the last part of its name on the KVM.
    static func downloadName(for image: String) -> String {
        let last = image.split(separator: "/").last.map(String.init) ?? image
        return last.isEmpty ? "download" : last
    }

    /// `name`, or "name 2.ext", "name 3.ext"… the first that is not in `taken`, as the Finder
    /// numbers copies.
    static func unusedName(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var number = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            if !taken.contains(candidate) { return candidate }
            number += 1
        }
    }

    /// Where a file called `name` can be saved in `folder` without replacing one.
    static func unusedURL(for name: String, in folder: URL, fileManager: FileManager = .default) -> URL {
        var taken: Set<String> = []
        var candidate = name
        while fileManager.fileExists(atPath: folder.appendingPathComponent(candidate).path) {
            taken.insert(candidate)
            candidate = unusedName(name, taken: taken)
        }
        return folder.appendingPathComponent(candidate)
    }
}

/// An upload or download the Files panel started, from waiting in line to done.
struct KVMFileTransfer: Identifiable, Equatable {
    enum Kind: Equatable {
        case upload(from: URL)
        case download
        /// The KVM downloads a file from the web into its storage itself (`write_remote`).
        case kvmDownload(from: URL, insecure: Bool)
    }

    enum Status: Equatable {
        case waiting
        case running
        /// A download, saved here.
        case saved(URL)
        case failed(String)
    }

    let id = UUID()
    let kind: Kind
    /// Its name on the KVM: the file downloaded, or what the upload is called there. An upload's
    /// is settled when it starts, so it can take a number if the name is taken by then.
    var name: String
    var done: Int64 = 0
    var total: Int64
    var startedAt: Date?
    var status: Status = .waiting
    /// Mounted on the target this way once it is on the KVM, as the Files panel's Mount does:
    /// "Upload and mount" on a drop on the video.
    var mountWhenDone: KVMMountMode?

    var isUpload: Bool {
        if case .upload = kind { return true }
        return false
    }

    var isKVMDownload: Bool {
        if case .kvmDownload = kind { return true }
        return false
    }

    /// Waiting or running: still to finish.
    var isActive: Bool { status == .waiting || status == .running }

    var fraction: Double? {
        total > 0 ? min(Double(done) / Double(total), 1) : nil
    }

    /// Bytes a second since it started.
    func rate(now: Date = Date()) -> Double? {
        guard let startedAt, done > 0 else { return nil }
        let elapsed = now.timeIntervalSince(startedAt)
        return elapsed > 0.5 ? Double(done) / elapsed : nil
    }
}

/// The Files panel's state for one session: the KVM's storage, the transfers in line, and the
/// operation under way. The session's rather than the panel's, so an upload carries on when the
/// panel closes. Transfers go one at a time, as kvmd works on its storage one thing at a time.
@MainActor
final class KVMFilesModel: ObservableObject {
    @Published private(set) var state: KVMStorageState?
    @Published private(set) var functions: KVMUSBFunctions?
    @Published private(set) var transfers: [KVMFileTransfer] = []
    @Published private(set) var busy: Busy?
    /// Why the storage could not be read, shown in place of the files.
    @Published private(set) var loadError: String?
    /// The last thing that failed, for the panel's error strip.
    @Published var message: String?
    /// Told when an upload finishes or fails (not when it is cancelled); the session sends it as
    /// a notification.
    var notify: ((OverlookNotificationEvent) -> Void)?

    /// An operation on the storage the panel waits for.
    enum Busy: Equatable {
        case sharing
        case unsharing
        case mounting(String)
        case ejecting
        case deleting(String)
        case erasing
        case turningOn
    }

    /// The session's client; nil while disconnected.
    var client: @MainActor () -> GLKVMClient?
    /// Where downloads go: ~/Downloads.
    var downloadsFolder: () -> URL = {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }

    private var runner: Task<Void, Never>?
    private var running: (id: UUID, work: Task<Void, Never>)?
    /// The file a finished transfer asked to have mounted, mounted once the storage is read again.
    private var pendingMount: (name: String, mode: KVMMountMode)?
    private var cancellables: Set<AnyCancellable> = []

    init(client: @escaping @MainActor () -> GLKVMClient? = { nil }) {
        self.client = client
    }

    /// Follows the session's client: a new client, or none, starts over, ending any transfer on
    /// the old one.
    func follow(_ clients: AnyPublisher<GLKVMClient?, Never>) {
        clients
            .map { $0.map(ObjectIdentifier.init) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.reset() }
            .store(in: &cancellables)
    }

    /// Ends every transfer and forgets the storage.
    func reset() {
        runner?.cancel()
        runner = nil
        running?.work.cancel()
        running = nil
        pendingMount = nil
        transfers = []
        state = nil
        functions = nil
        busy = nil
        loadError = nil
        message = nil
    }

    // MARK: - Reading

    /// A transfer is moving. kvmd holds its storage lock for the whole of one, so a read of the
    /// state would wait for it to finish (and time out); the panel does not poll meanwhile.
    var isTransferring: Bool { transfers.contains { $0.status == .running } }

    func refresh() async {
        guard let client = client() else {
            state = nil
            return
        }
        do {
            let state = try await client.getStorageState()
            guard self.client() === client else { return }
            self.state = state
            loadError = nil
        } catch {
            guard self.client() === client, !Task.isCancelled else { return }
            loadError = Self.describe(error)
        }
        if functions == nil {
            let functions = (try? await client.getUSBFunctions()) ?? .unknown
            guard self.client() === client else { return }
            self.functions = functions
        }
    }

    // MARK: - Transfers

    /// Queues `urls` for upload. Folders are skipped: kvmd takes files. With `mode`, the first
    /// file is mounted on the target that way once it is uploaded.
    func upload(_ urls: [URL], mountingFirstAs mode: KVMMountMode? = nil) {
        var skipped: [String] = []
        var mountMode = mode
        for url in urls {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { continue }
            if isFolder.boolValue {
                skipped.append(url.lastPathComponent)
                continue
            }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            var transfer = KVMFileTransfer(kind: .upload(from: url), name: KVMFileNames.uploadName(for: url), total: size)
            transfer.mountWhenDone = mountMode
            mountMode = nil
            transfers.append(transfer)
        }
        if !skipped.isEmpty {
            message = skipped.count == 1
                ? "“\(skipped[0])” is a folder. Upload the files in it instead."
                : "\(skipped.count) folders were skipped. Upload the files in them instead."
        }
        startNext()
    }

    func download(_ file: KVMStorageFile) {
        transfers.append(KVMFileTransfer(kind: .download, name: file.name, total: file.size))
        startNext()
    }

    /// Has the KVM download `url` into its storage as `name`, in line with the other transfers,
    /// and mount it `mode` once it is done. Its size is known once the KVM has started.
    func kvmDownload(_ url: URL, as name: String, insecure: Bool, mountingAs mode: KVMMountMode? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var transfer = KVMFileTransfer(kind: .kvmDownload(from: url, insecure: insecure), name: KVMFileNames.safeName(trimmed), total: 0)
        transfer.mountWhenDone = mode
        transfers.append(transfer)
        startNext()
    }

    /// Stops a transfer, or takes it out of line; a finished one's row is dismissed.
    func cancel(_ id: UUID) {
        if running?.id == id {
            running?.work.cancel()
        }
        transfers.removeAll { $0.id == id }
    }

    /// Removes the rows of finished transfers.
    func clearFinished() {
        transfers.removeAll { !$0.isActive }
    }

    private func startNext() {
        guard runner == nil else { return }
        runner = Task { [weak self] in
            while let self, !Task.isCancelled, let next = self.transfers.first(where: { $0.status == .waiting }) {
                await self.run(next)
            }
            self?.runner = nil
        }
    }

    private func run(_ transfer: KVMFileTransfer) async {
        guard let client = client() else {
            fail(transfer.id, "Not connected to the KVM.")
            return
        }
        let id = transfer.id
        let report: GLKVMClient.TransferProgress = { [weak self] done, total in
            Task { @MainActor in self?.progress(id, done: done, total: total) }
        }

        let work: Task<Void, Never>
        switch transfer.kind {
        case .upload(let source):
            if let free = state?.free, transfer.total > free {
                fail(id, "Not enough space on the KVM: it needs \(Self.bytes(transfer.total)), and \(Self.bytes(free)) is free.")
                return
            }
            let taken = Set((state?.files ?? []).map(\.name))
            let name = KVMFileNames.unusedName(transfer.name, taken: taken)
            update(id) { $0.name = name }
            begin(id)
            work = Task { [weak self] in
                do {
                    _ = try await client.msdUpload(fileAt: source, as: name, progress: report)
                    self?.transfers.removeAll { $0.id == id }
                    self?.notify?(.transfer(.upload, name: name, outcome: .finished))
                    if let mode = transfer.mountWhenDone {
                        self?.pendingMount = (name, mode)
                    }
                } catch {
                    self?.finish(id, error)
                }
            }
        case .kvmDownload(let source, let insecure):
            // Numbered as an upload is: kvmd refuses a name that is taken.
            let taken = Set((state?.files ?? []).map(\.name))
            let name = KVMFileNames.unusedName(transfer.name, taken: taken)
            update(id) { $0.name = name }
            begin(id)
            work = Task { [weak self] in
                do {
                    _ = try await client.msdWriteRemote(url: source, as: name, insecure: insecure, progress: report)
                    self?.transfers.removeAll { $0.id == id }
                    self?.notify?(.transfer(.kvmDownload, name: name, outcome: .finished))
                    if let mode = transfer.mountWhenDone {
                        self?.pendingMount = (name, mode)
                    }
                } catch {
                    if Self.isCancellation(error) {
                        self?.notify?(.transfer(.kvmDownload, name: name, outcome: .stopped))
                    }
                    self?.finish(id, error)
                }
            }
        case .download:
            let folder = downloadsFolder()
            begin(id)
            work = Task { [weak self] in
                do {
                    let saved = try await client.msdDownload(image: transfer.name, into: folder, progress: report)
                    self?.update(id) {
                        $0.status = .saved(saved)
                        $0.done = $0.total
                    }
                } catch {
                    self?.finish(id, error)
                }
            }
        }
        running = (id, work)
        await work.value
        if running?.id == id { running = nil }
        await refresh()
        // After the read, so the new file is known and whatever is mounted is ejected first, and
        // before the next transfer, as kvmd does one thing at a time with its storage.
        if let pending = pendingMount, !Task.isCancelled {
            pendingMount = nil
            await mount(KVMStorageFile(name: pending.name, size: 0), as: pending.mode)
        }
    }

    private func begin(_ id: UUID) {
        update(id) {
            $0.status = .running
            $0.startedAt = Date()
        }
    }

    private func progress(_ id: UUID, done: Int64, total: Int64) {
        update(id) {
            guard $0.status == .running else { return }
            $0.done = done
            if total > 0 { $0.total = total }
        }
    }

    private func finish(_ id: UUID, _ error: Error) {
        if Self.isCancellation(error) {
            transfers.removeAll { $0.id == id }
        } else {
            fail(id, Self.describe(error))
        }
    }

    private func fail(_ id: UUID, _ reason: String) {
        update(id) { $0.status = .failed(reason) }
        guard let transfer = transfers.first(where: { $0.id == id }) else { return }
        switch transfer.kind {
        case .upload:
            notify?(.transfer(.upload, name: transfer.name, outcome: .failed(reason)))
        case .kvmDownload:
            notify?(.transfer(.kvmDownload, name: transfer.name, outcome: .failed(reason)))
        case .download:
            break
        }
    }

    private func update(_ id: UUID, _ change: (inout KVMFileTransfer) -> Void) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        change(&transfers[index])
    }

    // MARK: - Operations

    /// Plugs the storage into the target as a USB drive, or unplugs it.
    func setShared(_ shared: Bool) async {
        await perform(shared ? .sharing : .unsharing) { client in
            if shared {
                try await client.msdPartitionConnect()
            } else {
                try await client.msdPartitionDisconnect()
            }
        }
    }

    /// Mounts `file` on the target, ejecting whatever image was mounted first.
    func mount(_ file: KVMStorageFile, as mode: KVMMountMode) async {
        let wasMounted = state?.mountedImage != nil
        await perform(.mounting(file.name)) { client in
            if wasMounted {
                try await client.setMsdConnected(false)
            }
            try await client.setMsdParams(image: file.name, cdrom: mode == .cdrom, rw: mode == .writableUSBStick)
            try await client.setMsdConnected(true)
        }
    }

    func eject() async {
        await perform(.ejecting) { client in
            try await client.setMsdConnected(false)
        }
    }

    func delete(_ file: KVMStorageFile) async {
        await perform(.deleting(file.name)) { client in
            try await client.msdRemove(image: file.name)
        }
    }

    /// Erases the KVM's storage: every file on it.
    func erase() async {
        await perform(.erasing) { client in
            try await client.msdPartitionFormat()
        }
    }

    /// Turns on a USB function the storage needs, or the storage feature itself (nil).
    func turnOn(_ function: KVMUSBFunctions.Function?) async {
        await perform(.turningOn) { client in
            if let function {
                try await client.setUSBFunction(function, enabled: true)
            } else {
                try await client.setMsdEnabled(true)
            }
        }
        if function != nil, let client = client() {
            functions = (try? await client.getUSBFunctions()) ?? .unknown
        }
    }

    private func perform(_ operation: Busy, _ work: (GLKVMClient) async throws -> Void) async {
        guard busy == nil, let client = client() else { return }
        busy = operation
        message = nil
        do {
            try await work(client)
        } catch {
            if self.client() === client {
                message = Self.describe(error)
            }
        }
        if self.client() === client {
            busy = nil
            await refresh()
        }
    }

    // MARK: - Wording

    nonisolated static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        return (error as? URLError)?.code == .cancelled
    }

    /// The KVM's own reason when it gave one.
    nonisolated static func describe(_ error: Error) -> String {
        if let error = error as? GLKVMClient.ClientError {
            switch error {
            case .httpError(507, _):
                return "There isn't enough space on the KVM."
            case .httpError(let status, let body):
                if let body, !body.isEmpty, body.count < 300 { return body }
                return "The KVM refused it (HTTP \(status))."
            case .decodingFailed:
                return "The KVM's reply couldn't be read."
            case .invalidBaseURL, .invalidURL:
                return "The KVM's address isn't valid."
            }
        }
        if let error = error as? URLError, error.code == .timedOut {
            return "The KVM didn't answer in time. It may be busy with another transfer."
        }
        return error.localizedDescription
    }
}

// MARK: - Dropping files on the video

/// A file dragged over the video, as the drag's pasteboard has it.
struct KVMDraggedFile: Equatable {
    var name: String
    var size: Int64
    var isFolder: Bool

    init(name: String, size: Int64 = 0, isFolder: Bool = false) {
        self.name = name
        self.size = size
        self.isFolder = isFolder
    }

    init(url: URL) {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        self.init(
            name: url.lastPathComponent,
            size: Int64(values?.fileSize ?? 0),
            isFolder: values?.isDirectory ?? false
        )
    }
}

/// What files dragged over a console window's video can do, worked out from the files and the
/// KVM's storage so the drop areas and the drop agree. The areas sit side by side over the video,
/// each an equal share of its width.
enum KVMVideoDrop: Equatable {
    /// No drop areas: not connected, the storage not read yet, or a KVM without storage.
    case hidden
    /// One area saying why nothing can be dropped; a drop does nothing.
    case refused(String)
    /// The areas to drop on, left to right.
    case areas([Area])

    enum Area: Equatable {
        case upload
        /// Upload, then mount the (first) file on the target this way.
        case uploadAndMount(KVMMountMode)

        var title: String {
            switch self {
            case .upload: return "Upload to the KVM"
            case .uploadAndMount(.cdrom): return "Upload and mount as CD"
            case .uploadAndMount: return "Upload and mount as USB stick"
            }
        }

        var systemImage: String {
            switch self {
            case .upload: return "square.and.arrow.up"
            case .uploadAndMount(.cdrom): return "opticaldisc"
            case .uploadAndMount: return "externaldrive"
            }
        }

        var mountMode: KVMMountMode? {
            if case .uploadAndMount(let mode) = self { return mode }
            return nil
        }
    }

    static let folderMessage = "Folders can't be uploaded; drop the files in them."
    static let sharedMessage = "The storage is shared with the target. Turn sharing off in the Files panel to upload."

    /// `files` over the video of a window that is connected or not, with the storage as last
    /// read. "Upload and mount" is offered only when every file is a disk image the panel would
    /// offer Mount for, as the first file's default mount, and not while the KVM's USB CD-ROM
    /// drive is off (Mount is off in the panel then too).
    static func offer(
        for files: [KVMDraggedFile],
        isConnected: Bool,
        state: KVMStorageState?,
        functions: KVMUSBFunctions?
    ) -> KVMVideoDrop {
        guard isConnected, let first = files.first, let state, state.isEnabled, state.hasStorage else {
            return .hidden
        }
        if state.isShared {
            return .refused(sharedMessage)
        }
        if files.contains(where: \.isFolder) {
            return .refused(folderMessage)
        }
        var areas: [Area] = [.upload]
        if files.allSatisfy({ KVMStorageFile.isDiskImage(name: $0.name) }), functions?.isOff(.imageDrive) != true {
            areas.append(.uploadAndMount(KVMStorageFile.defaultMount(forName: first.name)))
        }
        return .areas(areas)
    }

    /// The area under the pointer at `x` across a video `width` wide, for `count` areas.
    static func areaIndex(atX x: CGFloat, width: CGFloat, count: Int) -> Int? {
        guard count > 0, width > 0 else { return nil }
        let index = Int((x / width * CGFloat(count)).rounded(.down))
        return min(max(index, 0), count - 1)
    }

    /// The line under an area's title: the file's name and size, or how many files.
    static func summary(of files: [KVMDraggedFile]) -> String {
        guard files.count == 1, let file = files.first else { return "\(files.count) files" }
        return "\(file.name) · \(KVMFilesModel.bytes(file.size))"
    }
}

// MARK: - The KVM downloading from a URL

/// One line of kvmd's `write_remote` stream: how far the download has got, or why it failed
/// (see `GLKVMClient.msdWriteRemote`).
enum KVMRemoteWriteReply: Equatable {
    case progress(GLKVMMSDWriteImageInfo)
    case failed(String)

    /// The stream ended before the file did, with no reason given.
    static let cutOffMessage = "The download stopped before the end of the file."

    /// Nil for a line that is neither, such as a blank one.
    init?(line: String) {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)) else { return nil }
        let result = json["result"]
        if json["ok"]?.boolValue == false {
            let reason = [result?["error_msg"]?.stringValue, result?["error"]?.stringValue]
                .compactMap { $0 }
                .first { !$0.isEmpty }
            self = .failed(reason ?? "The KVM couldn't download the file.")
            return
        }
        guard let image = result?["image"], let name = image["name"]?.stringValue else { return nil }
        self = .progress(GLKVMMSDWriteImageInfo(
            name: name,
            size: image["size"]?.intValue ?? 0,
            written: image["written"]?.intValue ?? 0
        ))
    }
}
