import Foundation
import Testing
@testable import Overlook

/// kvmd's `GET /api/msd` replies (the otg MSD plugin's `get_state`).
private enum StorageReplies {
    /// Two files, one image mounted as a CD/DVD, the storage not shared.
    static let mounted: JSONValue = .object([
        "enabled": .bool(true),
        "online": .bool(true),
        "busy": .bool(false),
        "storage": .object([
            "images": .object([
                "debian.iso": .object(["complete": .bool(true), "removable": .bool(true), "size": .int(661_651_456), "mod_ts": .double(1_764_400_000.5)]),
                "notes.txt": .object(["complete": .bool(false), "removable": .bool(true), "size": .int(1_024), "mod_ts": .double(1_764_300_000)]),
                "Backups/b.img": .object(["complete": .bool(true), "removable": .bool(true), "size": .int(2_048), "mod_ts": .int(1_764_200_000)]),
            ]),
            "parts": .object(["": .object(["size": .int(31_914_983_424), "free": .int(31_000_000_000), "writable": .bool(true)])]),
            "downloading": .null,
            "uploading": .object(["name": .string("big.iso"), "size": .int(4_000), "written": .int(1_000)]),
        ]),
        "drive": .object([
            "image": .object(["name": .string("debian.iso"), "complete": .bool(true), "in_storage": .bool(true), "size": .int(661_651_456), "mod_ts": .double(1_764_400_000.5)]),
            "connected": .bool(true),
            "cdrom": .bool(true),
            "rw": .bool(false),
        ]),
        "drive_partition": .object(["image": .null, "connected": .bool(false), "cdrom": .bool(false), "rw": .bool(true)]),
        "available_devices": .object([:]),
    ])

    /// MSD turned off (`set_enabled?enabled=false`): kvmd nulls the storage and the drives.
    static let disabled: JSONValue = .object([
        "enabled": .bool(false),
        "online": .bool(false),
        "busy": .bool(false),
        "storage": .null,
        "drive": .null,
        "drive_partition": .null,
        "available_devices": .object([:]),
    ])

    /// Shared with the target as a USB drive.
    static let shared: JSONValue = .object([
        "enabled": .bool(true),
        "busy": .bool(false),
        "storage": .object(["images": .object([:]), "parts": .object(["": .object(["size": .int(1_000), "free": .int(1_000)])])]),
        "drive": .object(["image": .null, "connected": .bool(false), "cdrom": .bool(false), "rw": .bool(false)]),
        "drive_partition": .object(["image": .object(["name": .string("media")]), "connected": .bool(true), "cdrom": .bool(false), "rw": .bool(true)]),
    ])

    static func state(files: [String: Int], free: Int = 1_000_000, mounted: String? = nil) -> JSONValue {
        var images: [String: JSONValue] = [:]
        for (name, size) in files {
            images[name] = .object(["complete": .bool(true), "removable": .bool(true), "size": .int(size), "mod_ts": .int(1_764_000_000)])
        }
        return .object([
            "enabled": .bool(true),
            "busy": .bool(false),
            "storage": .object(["images": .object(images), "parts": .object(["": .object(["size": .int(2_000_000), "free": .int(free)])])]),
            "drive": .object([
                "image": mounted.map { .object(["name": .string($0)]) } ?? .null,
                "connected": .bool(mounted != nil),
                "cdrom": .bool(true),
                "rw": .bool(false),
            ]),
            "drive_partition": .object(["connected": .bool(false)]),
        ])
    }
}

private func ok(_ result: JSONValue = .object([:])) -> StubDevice.Response { .ok(result) }

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KVMStorageTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

// MARK: - Reading the state

struct KVMStorageStateTests {
    @Test func filesSpaceAndTheMountedImage() {
        let state = KVMStorageState(StorageReplies.mounted)
        #expect(state.isEnabled)
        #expect(state.hasStorage)
        #expect(!state.isShared)
        // Sorted as the Finder sorts names.
        #expect(state.files.map(\.name) == ["Backups/b.img", "debian.iso", "notes.txt"])
        #expect(state.size == 31_914_983_424)
        #expect(state.free == 31_000_000_000)
        #expect(state.used == 914_983_424)
        #expect(state.mountedImage == "debian.iso")
        #expect(state.drive.map(KVMMountMode.init(drive:)) == .cdrom)
        #expect(state.uploading == KVMStorageState.Transfer(name: "big.iso", size: 4_000, done: 1_000))
        #expect(state.downloading == nil)

        let iso = state.files[1]
        #expect(iso.size == 661_651_456)
        #expect(iso.modified == Date(timeIntervalSince1970: 1_764_400_000.5))
        #expect(iso.isDiskImage)
        #expect(iso.defaultMount == .cdrom)
        #expect(state.files[0].isDiskImage)
        #expect(state.files[0].defaultMount == .usbStick)
        #expect(!state.files[2].isComplete)
        #expect(!state.files[2].isDiskImage)
    }

    @Test func turnedOffHasNoStorage() {
        let state = KVMStorageState(StorageReplies.disabled)
        #expect(!state.isEnabled)
        #expect(!state.hasStorage)
        #expect(state.files.isEmpty)
        #expect(state.drive == nil)
        #expect(state.mountedImage == nil)
    }

    @Test func sharedWithTheTarget() {
        let state = KVMStorageState(StorageReplies.shared)
        #expect(state.isShared)
        #expect(state.mountedImage == nil)
        #expect(state.free == 1_000)
    }

    @Test func aChosenImageIsMountedOnlyWhenConnected() {
        let drive = KVMStorageState.Drive(imageName: "a.iso", isConnected: false, isCDROM: false, isWritable: true)
        let state = KVMStorageState(drive: drive)
        #expect(state.mountedImage == nil)
        #expect(KVMMountMode(drive: drive) == .writableUSBStick)
    }

    @Test func usbFunctions() {
        let functions = KVMUSBFunctions(.object(["start_cdrom": .bool(false), "start_flash": .bool(true), "enable_keyboard": .bool(true)]))
        #expect(functions.isOff(.imageDrive))
        #expect(!functions.isOff(.storageDrive))
        // Not reported: nothing is held back.
        #expect(!KVMUSBFunctions(.object([:])).isOff(.imageDrive))
        #expect(!KVMUSBFunctions.unknown.isOff(.storageDrive))
    }
}

// MARK: - The eject reminder

struct KVMEjectReminderTests {
    @Test func shownUntilTurnedOff() throws {
        let suite = "KVMEjectReminderTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(KVMEjectReminder.isWanted(in: defaults))
        KVMEjectReminder.turnOff(in: defaults)
        #expect(!KVMEjectReminder.isWanted(in: defaults))
    }

    @Test func wording() {
        #expect(KVMEjectReminder.sharing.messageText == "Eject the drive on the target first")
        #expect(KVMEjectReminder.sharing.confirmTitle == "Turn Off Sharing")
        #expect(KVMEjectReminder.image("debian.iso").messageText == "Eject debian.iso on the target first")
        #expect(KVMEjectReminder.image("debian.iso").confirmTitle == "Eject")
        #expect(KVMEjectReminder.suppressionTitle == "Never show me this again")
        // The reason, a blank line, then how to eject on each kind of target.
        let sharing = KVMEjectReminder.sharing.informativeText.components(separatedBy: "\n")
        #expect(sharing[0].hasPrefix("Turning off sharing"))
        #expect(Array(sharing.dropFirst()) == [
            "",
            "Eject it on the target first:",
            "• Linux: Unmount the drive",
            "• Mac: Eject it in the Finder",
            "• Windows: Use Safely Remove Hardware from the taskbar",
        ])
        #expect(KVMEjectReminder.image("a.iso").informativeText.hasSuffix(KVMEjectReminder.howToEject))
    }
}

// MARK: - Names

struct KVMFileNamesTests {
    @Test func uploadNamesKvmdAccepts() {
        #expect(KVMFileNames.uploadName(for: URL(fileURLWithPath: "/tmp/debian.iso")) == "debian.iso")
        #expect(KVMFileNames.uploadName(for: URL(fileURLWithPath: "/tmp/.profile")) == "_profile")
        #expect(KVMFileNames.uploadName(for: URL(fileURLWithPath: "/tmp/lost+found")) == "_lost+found")
    }

    @Test func aTakenNameGetsANumber() {
        #expect(KVMFileNames.unusedName("a.iso", taken: []) == "a.iso")
        #expect(KVMFileNames.unusedName("a.iso", taken: ["a.iso"]) == "a 2.iso")
        #expect(KVMFileNames.unusedName("a.iso", taken: ["a.iso", "a 2.iso"]) == "a 3.iso")
        #expect(KVMFileNames.unusedName("README", taken: ["README"]) == "README 2")
    }

    @Test func downloadsUseTheLastPartOfTheName() {
        #expect(KVMFileNames.downloadName(for: "Backups/b.img") == "b.img")
        #expect(KVMFileNames.downloadName(for: "c.txt") == "c.txt")
    }

    @Test func aDownloadDoesNotReplaceAFile() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(KVMFileNames.unusedURL(for: "x.txt", in: folder).lastPathComponent == "x.txt")
        try Data("one".utf8).write(to: folder.appendingPathComponent("x.txt"))
        try Data("two".utf8).write(to: folder.appendingPathComponent("x 2.txt"))
        #expect(KVMFileNames.unusedURL(for: "x.txt", in: folder).lastPathComponent == "x 3.txt")
    }
}

// MARK: - Through the client

struct KVMStorageClientTests {
    @Test func theStateIsReadFromMSD() async throws {
        let stub = StubDevice { _ in ok(StorageReplies.mounted) }
        let state = try await stub.makeClient().getStorageState()
        #expect(state.files.count == 3)
        #expect(stub.requests(to: "/api/msd").first?.method == "GET")
    }

    @Test func anUploadRemovesWhatItLeavesHalfWritten() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("disk.img")
        try Data(count: 2_048).write(to: source)

        let stub = StubDevice { _ in
            ok(.object(["image": .object(["name": .string("disk.img"), "size": .int(2_048), "written": .int(2_048)])]))
        }
        let result = try await stub.makeClient().msdUpload(fileAt: source, as: "disk.img")
        #expect(result.image.written == 2_048)
        let request = try #require(stub.requests(to: "/api/msd/write").first)
        #expect(request.method == "POST")
        #expect(request.query == ["image": "disk.img", "remove_incomplete": "true"])
    }

    @Test func aRefusedUploadThrowsTheKVMsReason() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("big.iso")
        try Data(count: 16).write(to: source)

        let stub = StubDevice { _ in
            StubDevice.Response(status: 507, body: Data(#"{"ok": false, "result": {"error": "MsdNoSpaceError", "error_msg": "Not enough free space"}}"#.utf8))
        }
        do {
            _ = try await stub.makeClient().msdUpload(fileAt: source, as: "big.iso")
            Issue.record("The upload should have been refused")
        } catch let error as GLKVMClient.ClientError {
            guard case .httpError(507, let body) = error else {
                Issue.record("Expected a 507, got \(error)")
                return
            }
            #expect(body == "Not enough free space")
            #expect(KVMFilesModel.describe(error) == "There isn't enough space on the KVM.")
        }
    }

    @Test func aDownloadIsSavedUnderItsName() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("old".utf8).write(to: folder.appendingPathComponent("b.img"))

        let stub = StubDevice { _ in StubDevice.Response(body: Data("image bytes".utf8)) }
        let saved = try await stub.makeClient().msdDownload(image: "Backups/b.img", into: folder)
        #expect(saved.lastPathComponent == "b 2.img")
        #expect(try String(contentsOf: saved, encoding: .utf8) == "image bytes")
        #expect(stub.requests(to: "/api/msd/read").first?.query == ["image": "Backups/b.img"])
    }

    @Test func aRefusedDownloadSavesNothing() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stub = StubDevice { _ in
            StubDevice.Response(status: 400, body: Data(#"{"ok": false, "result": {"error": "MsdUnknownImageError", "error_msg": "The image is not found in the storage"}}"#.utf8))
        }
        await #expect(throws: GLKVMClient.ClientError.self) {
            _ = try await stub.makeClient().msdDownload(image: "gone.iso", into: folder)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func eraseFormatsTheKVMsOwnStorage() async throws {
        let stub = StubDevice { _ in ok() }
        try await stub.makeClient().msdPartitionFormat()
        #expect(stub.requests(to: "/api/msd/partition_format").first?.query == [:])
    }

    @Test func usbFunctionsAreReadWithoutWaiting() async throws {
        let stub = StubDevice { _ in ok(.object(["start_cdrom": .bool(true), "start_flash": .bool(false)])) }
        let client = try stub.makeClient()
        let functions = try await client.getUSBFunctions()
        #expect(functions == KVMUSBFunctions(imageDrive: true, storageDrive: false))
        #expect(stub.requests(to: "/api/system/otg_functions").first?.query == ["wait_ready": "false"])

        try await client.setUSBFunction(.storageDrive, enabled: true)
        let set = try #require(stub.requests(to: "/api/system/otg_functions").last)
        #expect(set.method == "POST")
        #expect(set.query == ["start_flash": "true"])
    }
}

// MARK: - The Files panel's model

@MainActor
struct KVMFilesModelTests {
    /// A KVM whose storage holds `files`, answering the calls the model makes.
    private func kvm(files: [String: Int] = [:], free: Int = 1_000_000, mounted: String? = nil) -> StubDevice {
        StubDevice { request in
            switch request.path {
            case "/api/msd":
                return ok(StorageReplies.state(files: files, free: free, mounted: mounted))
            case "/api/system/otg_functions":
                return ok(.object(["start_cdrom": .bool(true), "start_flash": .bool(true)]))
            case "/api/msd/write":
                let name = request.query["image"] ?? ""
                return ok(.object(["image": .object(["name": .string(name), "size": .int(0), "written": .int(0)])]))
            default:
                return ok()
            }
        }
    }

    @Test func refreshReadsTheStateAndTheUSBFunctions() async throws {
        let stub = kvm(files: ["a.txt": 10])
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        await model.refresh()
        #expect(model.state?.files.map(\.name) == ["a.txt"])
        #expect(model.functions == KVMUSBFunctions(imageDrive: true, storageDrive: true))
        #expect(model.loadError == nil)
    }

    @Test func uploadsGoOneAtATimeAndATakenNameGetsANumber() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("a.txt")
        let second = folder.appendingPathComponent("b.txt")
        try Data(count: 10).write(to: first)
        try Data(count: 20).write(to: second)

        let stub = kvm(files: ["a.txt": 10])
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        await model.refresh()

        model.upload([first, second, folder])
        // The folder is skipped, with a word about it.
        #expect(model.transfers.count == 2)
        #expect(model.message?.contains("is a folder") == true)

        #expect(await waitUntil { model.transfers.isEmpty })
        let names = stub.requests(to: "/api/msd/write").map { $0.query["image"] }
        #expect(names == ["a 2.txt", "b.txt"])
    }

    @Test func anUploadLargerThanTheFreeSpaceIsNotSent() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let big = folder.appendingPathComponent("big.iso")
        try Data(count: 500).write(to: big)

        let stub = kvm(free: 100)
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        await model.refresh()

        model.upload([big])
        #expect(await waitUntil {
            if case .failed = model.transfers.first?.status { return true }
            return false
        })
        guard case .failed(let reason)? = model.transfers.first?.status else { return }
        #expect(reason.hasPrefix("Not enough space on the KVM"))
        #expect(stub.requests(to: "/api/msd/write").isEmpty)
    }

    @Test func aDownloadGoesToTheDownloadsFolder() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stub = kvm(files: ["c.txt": 5])
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        model.downloadsFolder = { folder }
        await model.refresh()

        model.download(try #require(model.state?.files.first))
        #expect(await waitUntil {
            if case .saved = model.transfers.first?.status { return true }
            return false
        })
        guard case .saved(let url)? = model.transfers.first?.status else { return }
        #expect(url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(url.lastPathComponent == "c.txt")

        model.clearFinished()
        #expect(model.transfers.isEmpty)
    }

    @Test func mountingEjectsWhatWasMountedFirst() async throws {
        let stub = kvm(files: ["a.iso": 10, "b.img": 10], mounted: "a.iso")
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        await model.refresh()

        let image = try #require(model.state?.files.first { $0.name == "b.img" })
        await model.mount(image, as: .usbStick)

        let calls = stub.requests.filter { $0.path.hasPrefix("/api/msd/set_") }
        #expect(calls.map(\.path) == ["/api/msd/set_connected", "/api/msd/set_params", "/api/msd/set_connected"])
        #expect(calls.map(\.query) == [
            ["connected": "false"],
            ["image": "b.img", "cdrom": "false", "rw": "false"],
            ["connected": "true"],
        ])
        #expect(model.busy == nil)
    }

    @Test func sharingPlugsTheStorageIn() async throws {
        let stub = kvm()
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        await model.setShared(true)
        await model.setShared(false)
        #expect(stub.requests(to: "/api/msd/partition_connect").count == 1)
        #expect(stub.requests(to: "/api/msd/partition_disconnect").count == 1)
    }

    @Test func aRefusalIsShownAndTheModelIsFreeAgain() async throws {
        let stub = StubDevice { request in
            if request.path == "/api/msd/remove" {
                return StubDevice.Response(status: 400, body: Data(#"{"ok": false, "result": {"error_msg": "MSD is busy"}}"#.utf8))
            }
            return ok(StorageReplies.state(files: ["a.txt": 1]))
        }
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        await model.refresh()
        await model.delete(try #require(model.state?.files.first))
        #expect(model.message == "MSD is busy")
        #expect(model.busy == nil)
    }

    @Test func aNewClientStopsTheTransfers() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("slow.iso")
        try Data(count: 10).write(to: source)

        let stub = StubDevice { request in
            if request.path == "/api/msd/write" {
                try await Task.sleep(for: .seconds(30))
            }
            return ok(StorageReplies.state(files: [:]))
        }
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        await model.refresh()
        model.upload([source])
        #expect(await waitUntil { model.isTransferring })

        model.reset()
        #expect(model.transfers.isEmpty)
        #expect(model.state == nil)
        #expect(await waitUntil { !stub.cancelledRequests.isEmpty })
    }
}

// MARK: - Dropping files on the video

struct KVMVideoDropTests {
    private let ready = KVMStorageState(StorageReplies.state(files: [:]))
    private let functions = KVMUSBFunctions(imageDrive: true, storageDrive: true)

    private func offer(_ files: [KVMDraggedFile], isConnected: Bool = true, state: KVMStorageState?? = nil, functions: KVMUSBFunctions? = nil) -> KVMVideoDrop {
        KVMVideoDrop.offer(for: files, isConnected: isConnected, state: state ?? ready, functions: functions ?? self.functions)
    }

    @Test func nothingShowsWithoutAConnectedKVMWithStorage() {
        let iso = [KVMDraggedFile(name: "a.iso", size: 10)]
        #expect(offer(iso, isConnected: false) == .hidden)
        #expect(offer(iso, state: .some(nil)) == .hidden)
        #expect(offer(iso, state: KVMStorageState(StorageReplies.disabled)) == .hidden)
        #expect(offer(iso, state: KVMStorageState(isEnabled: true, hasStorage: false)) == .hidden)
        #expect(offer([]) == .hidden)
    }

    @Test func aFileIsUploaded() {
        #expect(offer([KVMDraggedFile(name: "notes.txt", size: 10)]) == .areas([.upload]))
        // Not every file is a disk image: no mount.
        #expect(offer([KVMDraggedFile(name: "a.iso"), KVMDraggedFile(name: "b.txt")]) == .areas([.upload]))
    }

    @Test func diskImagesCanBeMountedTheWayThePanelMountsThem() {
        #expect(offer([KVMDraggedFile(name: "debian.ISO")]) == .areas([.upload, .uploadAndMount(.cdrom)]))
        for name in ["disk.img", "fw.bin", "card.raw"] {
            #expect(offer([KVMDraggedFile(name: name)]) == .areas([.upload, .uploadAndMount(.usbStick)]))
        }
        // Several images: the first is the one mounted, so its type names the area.
        #expect(offer([KVMDraggedFile(name: "a.iso"), KVMDraggedFile(name: "b.img")]) == .areas([.upload, .uploadAndMount(.cdrom)]))
        // The KVM's USB CD-ROM drive is off, and the panel's Mount with it.
        #expect(offer([KVMDraggedFile(name: "a.iso")], functions: KVMUSBFunctions(imageDrive: false, storageDrive: true)) == .areas([.upload]))
        #expect(offer([KVMDraggedFile(name: "a.iso")], functions: .unknown) == .areas([.upload, .uploadAndMount(.cdrom)]))
    }

    @Test func foldersAreRefused() {
        let files = [KVMDraggedFile(name: "a.iso"), KVMDraggedFile(name: "ISOs", isFolder: true)]
        #expect(offer(files) == .refused("Folders can't be uploaded; drop the files in them."))
    }

    @Test func nothingIsUploadedWhileTheStorageIsShared() {
        let shared = KVMStorageState(StorageReplies.shared)
        let expected = KVMVideoDrop.refused("The storage is shared with the target. Turn sharing off in the Files panel to upload.")
        #expect(offer([KVMDraggedFile(name: "a.iso")], state: shared) == expected)
        #expect(offer([KVMDraggedFile(name: "ISOs", isFolder: true)], state: shared) == expected)
    }

    @Test func wording() {
        #expect(KVMVideoDrop.Area.upload.title == "Upload to the KVM")
        #expect(KVMVideoDrop.Area.uploadAndMount(.cdrom).title == "Upload and mount as CD")
        #expect(KVMVideoDrop.Area.uploadAndMount(.usbStick).title == "Upload and mount as USB stick")
        #expect(KVMVideoDrop.Area.uploadAndMount(.cdrom).mountMode == .cdrom)
        #expect(KVMVideoDrop.Area.upload.mountMode == nil)
        #expect(KVMVideoDrop.summary(of: [KVMDraggedFile(name: "a.iso", size: 2_000_000)]) == "a.iso · \(KVMFilesModel.bytes(2_000_000))")
        #expect(KVMVideoDrop.summary(of: [KVMDraggedFile(name: "a"), KVMDraggedFile(name: "b"), KVMDraggedFile(name: "c")]) == "3 files")
    }

    @Test func theAreaUnderThePointer() {
        #expect(KVMVideoDrop.areaIndex(atX: 100, width: 800, count: 2) == 0)
        #expect(KVMVideoDrop.areaIndex(atX: 399, width: 800, count: 2) == 0)
        #expect(KVMVideoDrop.areaIndex(atX: 400, width: 800, count: 2) == 1)
        #expect(KVMVideoDrop.areaIndex(atX: 800, width: 800, count: 2) == 1)
        #expect(KVMVideoDrop.areaIndex(atX: -5, width: 800, count: 2) == 0)
        #expect(KVMVideoDrop.areaIndex(atX: 700, width: 800, count: 1) == 0)
        #expect(KVMVideoDrop.areaIndex(atX: 10, width: 800, count: 0) == nil)
    }

    @Test func draggedFilesAreReadFromDisk() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("disk.img")
        try Data(count: 1_234).write(to: file)

        #expect(KVMDraggedFile(url: file) == KVMDraggedFile(name: "disk.img", size: 1_234))
        #expect(KVMDraggedFile(url: folder).isFolder)
    }
}

@MainActor
extension KVMFilesModelTests {
    @Test func uploadAndMountMountsTheFirstFileOnceItIsUp() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("debian.iso")
        let second = folder.appendingPathComponent("tools.iso")
        try Data(count: 10).write(to: first)
        try Data(count: 10).write(to: second)

        // The name is taken, and another image is mounted.
        let stub = kvm(files: ["debian.iso": 10, "old.img": 10], mounted: "old.img")
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        await model.refresh()

        model.upload([first, second], mountingFirstAs: .cdrom)
        #expect(await waitUntil { model.transfers.isEmpty && stub.requests(to: "/api/msd/write").count == 2 })
        #expect(await waitUntil { model.busy == nil })

        let calls = stub.requests.filter { $0.path == "/api/msd/write" || $0.path.hasPrefix("/api/msd/set_") }
        // Uploaded under its numbered name, then mounted the way Mount does it (the old image
        // ejected first), before the second file goes up; the second is not mounted.
        #expect(calls.map(\.path) == [
            "/api/msd/write",
            "/api/msd/set_connected",
            "/api/msd/set_params",
            "/api/msd/set_connected",
            "/api/msd/write",
        ])
        #expect(calls.map(\.query) == [
            ["image": "debian 2.iso", "remove_incomplete": "true"],
            ["connected": "false"],
            ["image": "debian 2.iso", "cdrom": "true", "rw": "false"],
            ["connected": "true"],
            ["image": "tools.iso", "remove_incomplete": "true"],
        ])
    }

    @Test func aFailedUploadIsNotMounted() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let big = folder.appendingPathComponent("big.img")
        try Data(count: 500).write(to: big)

        let stub = kvm(free: 100)
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        await model.refresh()

        model.upload([big], mountingFirstAs: .usbStick)
        #expect(await waitUntil {
            if case .failed = model.transfers.first?.status { return true }
            return false
        })
        try await Task.sleep(for: .milliseconds(100))
        #expect(stub.requests.filter { $0.path.hasPrefix("/api/msd/set_") }.isEmpty)
    }
}

// MARK: - The KVM downloading from a URL

/// kvmd's `write_remote` replies, as its handler writes them: `stream_json` lines (Python's
/// `json.dumps`, then CRLF) under HTTP 200 once the download has started, and an ordinary
/// error reply before that.
private enum RemoteWriteReplies {
    static func progress(_ name: String, size: Int, written: Int) -> String {
        #"{"ok": true, "result": {"image": {"name": "\#(name)", "size": \#(size), "written": \#(written)}}}"# + "\r\n"
    }

    static func failure(_ error: String, _ message: String) -> String {
        #"{"ok": false, "result": {"error": "\#(error)", "error_msg": "\#(message)"}}"# + "\r\n"
    }

    /// The file opened, two progress lines, and the last once it is complete.
    static func finished(_ name: String, size: Int = 784) -> String {
        progress(name, size: size, written: 0)
            + progress(name, size: size, written: 312)
            + progress(name, size: size, written: 700)
            + progress(name, size: size, written: size)
    }

    /// The server's connection broke partway: a progress line, then the exception.
    static func brokeOff(_ name: String) -> String {
        progress(name, size: 784, written: 0)
            + progress(name, size: 784, written: 312)
            + failure("ClientPayloadError", "Response payload is not completed")
    }

    static func stream(_ text: String) -> StubDevice.Response {
        StubDevice.Response(body: Data(text.utf8), headers: ["Content-Type": "application/x-ndjson"])
    }

    /// Too little space, found before the download starts (`make_json_exception(ex, 507)`).
    static let noSpace = StubDevice.Response(
        status: 507,
        body: Data(#"{"ok": false, "result": {"error": "MsdNoSpaceError", "error_msg": "storage space is insufficient"}}"#.utf8)
    )
}

/// Progress reports, from whichever thread they come on.
private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var reports: [[Int64]] = []

    func append(_ done: Int64, _ total: Int64) {
        lock.withLock { reports.append([done, total]) }
    }

    var all: [[Int64]] { lock.withLock { reports } }
}

struct KVMRemoteWriteTests {
    @Test func streamedLinesAreRead() {
        let line = RemoteWriteReplies.progress("debian.iso", size: 784, written: 312).trimmingCharacters(in: .newlines)
        #expect(KVMRemoteWriteReply(line: line) == .progress(GLKVMMSDWriteImageInfo(name: "debian.iso", size: 784, written: 312)))

        let failure = RemoteWriteReplies.failure("ClientPayloadError", "Response payload is not completed").trimmingCharacters(in: .newlines)
        #expect(KVMRemoteWriteReply(line: failure) == .failed("Response payload is not completed"))
        // An exception with no message (a timeout's) is named by its kind.
        #expect(KVMRemoteWriteReply(line: #"{"ok": false, "result": {"error": "TimeoutError", "error_msg": ""}}"#) == .failed("TimeoutError"))

        #expect(KVMRemoteWriteReply(line: "") == nil)
        #expect(KVMRemoteWriteReply(line: "not json") == nil)
        #expect(KVMRemoteWriteReply(line: #"{"ok": true, "result": {}}"#) == nil)
    }

    @Test func theNameComesFromTheURL() {
        #expect(KVMFileNames.remoteName(for: "https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/debian-13.1.0-amd64-netinst.iso") == "debian-13.1.0-amd64-netinst.iso")
        #expect(KVMFileNames.remoteName(for: "https://example.com/files/My%20Disk%20%281%29.iso?token=abc#top") == "My Disk (1).iso")
        #expect(KVMFileNames.remoteName(for: "  https://example.com/a.img  ") == "a.img")
        #expect(KVMFileNames.remoteName(for: "https://example.com/") == "")
        #expect(KVMFileNames.remoteName(for: "https://example.com") == "")
        #expect(KVMFileNames.remoteName(for: "debian.iso") == "")
        // What is typed is made into a name kvmd takes, as an upload's is.
        #expect(KVMFileNames.safeName("isos/debian.iso") == "isos_debian.iso")
        #expect(KVMFileNames.safeName(".hidden") == "_hidden")
    }

    @Test func onlyAnHTTPURLCanBeDownloaded() {
        #expect(KVMFileNames.remoteURL(from: "https://example.com/a.iso")?.absoluteString == "https://example.com/a.iso")
        #expect(KVMFileNames.remoteURL(from: " http://192.168.1.5:8000/a.img\n")?.absoluteString == "http://192.168.1.5:8000/a.img")
        // kvmd takes a lowercase scheme only.
        #expect(KVMFileNames.remoteURL(from: "HTTPS://example.com/a.iso")?.absoluteString == "https://example.com/a.iso")
        for text in ["", "example.com/a.iso", "ftp://example.com/a.iso", "file:///tmp/a.iso", "https://", "https:///a.iso"] {
            #expect(KVMFileNames.remoteURL(from: text) == nil, "\(text)")
        }
    }

    @Test func theRequestCarriesEveryQueryItem() async throws {
        let stub = StubDevice { _ in RemoteWriteReplies.stream(RemoteWriteReplies.finished("debian.iso")) }
        // The source's own query has to arrive whole, not split into the KVM's.
        let source = try #require(URL(string: "https://example.com/get?file=debian.iso&sig=a+b/c%3D%3D"))
        _ = try await stub.makeClient().msdWriteRemote(url: source, as: "debian & more.iso", insecure: true)

        let request = try #require(stub.requests(to: "/api/msd/write_remote").first)
        #expect(request.method == "POST")
        #expect(request.query == [
            "url": source.absoluteString,
            "image": "debian & more.iso",
            "insecure": "true",
            "remove_incomplete": "true",
        ])

        _ = try await stub.makeClient().msdWriteRemote(url: source, as: "b.iso", insecure: false)
        #expect(stub.requests(to: "/api/msd/write_remote").last?.query["insecure"] == "false")
    }

    @Test func progressIsReportedAsTheKVMStreamsIt() async throws {
        let stub = StubDevice { _ in RemoteWriteReplies.stream(RemoteWriteReplies.finished("debian.iso")) }
        let log = ProgressLog()
        let result = try await stub.makeClient().msdWriteRemote(
            url: try #require(URL(string: "https://example.com/debian.iso")),
            as: "debian.iso",
            insecure: false,
            progress: { done, total in log.append(done, total) }
        )
        #expect(result == GLKVMMSDWriteImageInfo(name: "debian.iso", size: 784, written: 784))
        #expect(log.all == [[0, 784], [312, 784], [700, 784], [784, 784]])
    }

    @Test func aFailurePartwayIsTheKVMsReason() async throws {
        let stub = StubDevice { _ in RemoteWriteReplies.stream(RemoteWriteReplies.brokeOff("debian.iso")) }
        do {
            _ = try await stub.makeClient().msdWriteRemote(url: try #require(URL(string: "https://example.com/debian.iso")), as: "debian.iso", insecure: false)
            Issue.record("The download should have failed")
        } catch {
            #expect(KVMFilesModel.describe(error) == "Response payload is not completed")
        }
    }

    @Test func aStreamThatEndsShortIsAFailure() async throws {
        let stub = StubDevice { _ in
            RemoteWriteReplies.stream(RemoteWriteReplies.progress("a.iso", size: 784, written: 0) + RemoteWriteReplies.progress("a.iso", size: 784, written: 312))
        }
        do {
            _ = try await stub.makeClient().msdWriteRemote(url: try #require(URL(string: "https://example.com/a.iso")), as: "a.iso", insecure: false)
            Issue.record("The download should have failed")
        } catch {
            #expect(KVMFilesModel.describe(error) == KVMRemoteWriteReply.cutOffMessage)
        }
    }

    @Test func aRefusalBeforeTheDownloadStartsIsTheKVMs() async throws {
        let stub = StubDevice { _ in RemoteWriteReplies.noSpace }
        do {
            _ = try await stub.makeClient().msdWriteRemote(url: try #require(URL(string: "https://example.com/big.iso")), as: "big.iso", insecure: false)
            Issue.record("The download should have been refused")
        } catch {
            #expect(KVMFilesModel.describe(error) == "There isn't enough space on the KVM.")
        }
    }
}

@MainActor
struct KVMDownloadFromURLModelTests {
    /// A KVM with `files` that answers `write_remote` with `reply`.
    private func kvm(files: [String: Int] = [:], reply: @escaping @Sendable (StubDevice.Request) async throws -> StubDevice.Response) -> StubDevice {
        StubDevice { request in
            switch request.path {
            case "/api/msd":
                return .ok(StorageReplies.state(files: files))
            case "/api/system/otg_functions":
                return .ok(.object(["start_cdrom": .bool(true), "start_flash": .bool(true)]))
            case "/api/msd/write_remote":
                return try await reply(request)
            default:
                return .ok()
            }
        }
    }

    @Test func aDownloadTakesANumberAndIsMountedWhenDone() async throws {
        let stub = kvm(files: ["debian.iso": 10]) { request in
            RemoteWriteReplies.stream(RemoteWriteReplies.finished(request.query["image"] ?? ""))
        }
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        var events: [OverlookNotificationEvent] = []
        model.notify = { events.append($0) }
        await model.refresh()

        let source = try #require(URL(string: "https://example.com/debian.iso"))
        model.kvmDownload(source, as: " debian.iso ", insecure: false, mountingAs: .cdrom)
        #expect(await waitUntil { model.transfers.isEmpty && stub.requests(to: "/api/msd/set_connected").count == 1 })
        #expect(await waitUntil { model.busy == nil })

        #expect(events == [.transfer(.kvmDownload, name: "debian 2.iso", outcome: .finished)])
        let calls = stub.requests.filter { $0.path == "/api/msd/write_remote" || $0.path.hasPrefix("/api/msd/set_") }
        #expect(calls.map(\.path) == ["/api/msd/write_remote", "/api/msd/set_params", "/api/msd/set_connected"])
        #expect(calls.map(\.query) == [
            ["url": "https://example.com/debian.iso", "image": "debian 2.iso", "insecure": "false", "remove_incomplete": "true"],
            ["image": "debian 2.iso", "cdrom": "true", "rw": "false"],
            ["connected": "true"],
        ])
    }

    @Test func aFailureShowsTheKVMsReason() async throws {
        let stub = kvm { _ in RemoteWriteReplies.stream(RemoteWriteReplies.brokeOff("a.img")) }
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        var events: [OverlookNotificationEvent] = []
        model.notify = { events.append($0) }
        await model.refresh()

        model.kvmDownload(try #require(URL(string: "https://example.com/a.img")), as: "a.img", insecure: false, mountingAs: .usbStick)
        #expect(await waitUntil {
            if case .failed = model.transfers.first?.status { return true }
            return false
        })
        #expect(model.transfers.first?.status == .failed("Response payload is not completed"))
        #expect(events == [.transfer(.kvmDownload, name: "a.img", outcome: .failed("Response payload is not completed"))])
        #expect(stub.requests.filter { $0.path.hasPrefix("/api/msd/set_") }.isEmpty)
    }

    @Test func stopCancelsTheRequestAndTheKVMRemovesThePartialFile() async throws {
        let stub = kvm { _ in
            try await Task.sleep(for: .seconds(30))
            return RemoteWriteReplies.stream("")
        }
        let client = try stub.makeClient()
        let model = KVMFilesModel { client }
        var events: [OverlookNotificationEvent] = []
        model.notify = { events.append($0) }
        await model.refresh()

        model.kvmDownload(try #require(URL(string: "https://example.com/big.iso")), as: "big.iso", insecure: false)
        #expect(await waitUntil { model.isTransferring })
        // Its size isn't known until the KVM has started.
        #expect(model.transfers.first?.fraction == nil)

        model.cancel(try #require(model.transfers.first?.id))
        #expect(model.transfers.isEmpty)
        #expect(await waitUntil { !stub.cancelledRequests.isEmpty })
        // The request asked the KVM to delete what it had written if it stopped partway.
        #expect(stub.cancelledRequests.first?.path == "/api/msd/write_remote")
        #expect(stub.cancelledRequests.first?.query["remove_incomplete"] == "true")
        #expect(await waitUntil { !events.isEmpty })
        #expect(events == [.transfer(.kvmDownload, name: "big.iso", outcome: .stopped)])
    }
}
