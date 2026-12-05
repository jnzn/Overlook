import Foundation
import Testing
@testable import Overlook

/// A KVM that downloads, installs and restarts the way the RM10's web interface expects: the
/// download grows with each `download_info`, `start` answers as told, and after a started install
/// kvmd stops answering once and then turns down the old token until the session signs in again.
final class FakeFirmwareKVM: @unchecked Sendable {
    private let lock = NSLock()
    let latest = "V1.10.3 release1"
    let total: Int64 = 3_000
    /// Added to the download by each `download_info`; 0 holds it partway.
    let step: Int64
    /// What `start` answers.
    let installReply: JSONValue
    private var installedVersion = "V1.10.1 release2"
    private var downloaded: Int64 = 0
    private var restarted = false
    private var signedInAgain = false
    private var checksWhileDown = 0

    /// How many `auth/check`s fail after a started install: the KVM restarting, or, with a large
    /// number, gone from this address for good.
    let checksDownAfterInstall: Int

    init(step: Int64 = 1_500, checksDownAfterInstall: Int = 1, installReply: JSONValue = .object([
        "status": .string("Upgrade started"), "firmware_valid": .bool(true), "signature_valid": .bool(true),
    ])) {
        self.step = step
        self.checksDownAfterInstall = checksDownAfterInstall
        self.installReply = installReply
    }

    /// The window's Reconnect, in place: the session signs in again.
    func signInAgain() { lock.withLock { signedInAgain = true } }

    func handle(_ request: StubDevice.Request) async throws -> StubDevice.Response {
        let refused = lock.withLock { restarted && !signedInAgain }
        switch request.path {
        case "/api/upgrade/compare":
            if refused { return StubDevice.Response(status: 401, body: Data()) }
            let installed = lock.withLock { installedVersion }
            return .ok(.object([
                "local_version": .string(installed), "local_model": .string("RM10"),
                "server_version": .string(latest), "release_note": .string("Fixes."),
            ]))
        case "/api/upgrade/version":
            if refused { return StubDevice.Response(status: 401, body: Data()) }
            return .ok(.object(["version": .string(lock.withLock { installedVersion }), "model": .string("RM10")]))
        case "/api/upgrade/download":
            return .ok(.object(["size": .int(Int(total))]))
        case "/api/upgrade/download_info":
            let size = lock.withLock { () -> Int64 in
                downloaded = min(downloaded + step, total)
                return downloaded
            }
            return .ok(.object(["size": .int(Int(size)), "total_size": .int(Int(total))]))
        case "/api/upgrade/start":
            if case .object(let reply) = installReply, reply["status"] == .string("Upgrade started") {
                lock.withLock {
                    restarted = true
                    checksWhileDown = checksDownAfterInstall
                    installedVersion = latest
                }
            }
            return .ok(installReply)
        case "/api/auth/check":
            let down = lock.withLock { () -> Bool in
                guard checksWhileDown > 0 else { return false }
                checksWhileDown -= 1
                return true
            }
            if down { throw URLError(.cannotConnectToHost) }
            return refused ? StubDevice.Response(status: 401, body: Data()) : .ok()
        default:
            return .ok()
        }
    }
}

@MainActor
@Suite("Firmware update")
struct FirmwareUpdateTests {
    private func fixture(_ kvm: FakeFirmwareKVM) async throws -> SettingsPanelFixture {
        let fixture = try SettingsPanelFixture(device: StubDevice { try await kvm.handle($0) }, config: [:])
        fixture.model.reconnectSession = { kvm.signInAgain() }
        await fixture.actions.checkFirmware()
        return fixture
    }

    @Test func downloadsInstallsWaitsForTheRestartAndReconnects() async throws {
        let kvm = FakeFirmwareKVM()
        let fixture = try await fixture(kvm)
        #expect(fixture.connection.firmware?.isUpdateAvailable == true)

        fixture.actions.updateFirmware()
        #expect(fixture.model.firmwareUpdate.isBusy)
        #expect(await waitUntil(timeout: .seconds(20)) { !fixture.model.firmwareUpdate.isBusy })

        #expect(fixture.model.firmwareUpdate == .finished("Updated to V1.10.3 release1."))
        #expect(fixture.connection.firmware?.installed == "V1.10.3 release1")
        #expect(fixture.connection.firmware?.isUpdateAvailable == false)
        // Keeping settings, as the web interface does unless told otherwise.
        #expect(fixture.device.requests(to: "/api/upgrade/start").map(\.query) == [["save_config": "true"]])
        #expect(fixture.device.requests(to: "/api/upgrade/download_info").count == 2)
        #expect(fixture.device.requests(to: "/api/upgrade/download_cancel").isEmpty)
        #expect(fixture.model.firmwareUpdateTask == nil)
    }

    @Test func aKVMFoundAtAnotherAddressDuringTheWaitEndsTheWait() async throws {
        // The KVM never answers at its old address again: it came back with a new DHCP lease.
        let kvm = FakeFirmwareKVM(checksDownAfterInstall: 1_000)
        let fixture = try await fixture(kvm)
        var reconnects = 0
        fixture.model.reconnectSession = { reconnects += 1 }

        fixture.actions.updateFirmware()
        #expect(await waitUntil(timeout: .seconds(10)) {
            if case .restarting = fixture.model.firmwareUpdate { return true }
            return false
        })
        // Search for KVM found it and the window signed in there: a new client, which reads the
        // version the KVM now runs.
        kvm.signInAgain()
        fixture.connection.glkvmClient = try fixture.device.makeClient()

        #expect(await waitUntil(timeout: .seconds(15)) { !fixture.model.firmwareUpdate.isBusy })
        #expect(fixture.model.firmwareUpdate == .finished("Updated to V1.10.3 release1."))
        // Already signed in again: the update doesn't reconnect a second time.
        #expect(reconnects == 0)
    }

    @Test func aBadSignatureInstallsNothingAndCancelsTheDownload() async throws {
        let kvm = FakeFirmwareKVM(installReply: .object([
            "status": .string("Upgrade failed"), "firmware_valid": .bool(true), "signature_valid": .bool(false),
        ]))
        let fixture = try await fixture(kvm)

        fixture.actions.updateFirmware()
        #expect(await waitUntil(timeout: .seconds(10)) { !fixture.model.firmwareUpdate.isBusy })

        guard case .failed(let message) = fixture.model.firmwareUpdate else {
            Issue.record("Expected a failure, got \(fixture.model.firmwareUpdate)")
            return
        }
        #expect(message.contains("signature"))
        #expect(fixture.device.requests(to: "/api/upgrade/download_cancel").count == 1)
        #expect(fixture.device.requests(to: "/api/auth/check").isEmpty)
    }

    @Test func aFailedVerificationInstallsNothing() async throws {
        let kvm = FakeFirmwareKVM(installReply: .object(["status": .string("Upgrade failed")]))
        let fixture = try await fixture(kvm)

        fixture.actions.updateFirmware()
        #expect(await waitUntil(timeout: .seconds(10)) { !fixture.model.firmwareUpdate.isBusy })

        #expect(fixture.model.firmwareUpdate == .failed("The KVM could not verify the download, so it did not install it."))
        #expect(fixture.device.requests(to: "/api/auth/check").isEmpty)
    }

    @Test func cancellingTheDownloadCancelsItOnTheKVM() async throws {
        let kvm = FakeFirmwareKVM(step: 0)
        let fixture = try await fixture(kvm)

        fixture.actions.updateFirmware()
        #expect(await waitUntil(timeout: .seconds(5)) {
            fixture.model.firmwareUpdate == .downloading(fraction: 0)
        })
        fixture.actions.cancelFirmwareDownload()
        #expect(await waitUntil(timeout: .seconds(5)) { fixture.model.firmwareUpdate == .idle })

        #expect(fixture.device.requests(to: "/api/upgrade/download_cancel").count == 1)
        #expect(fixture.device.requests(to: "/api/upgrade/start").isEmpty)
    }

    @Test func noUpdateIsStartedWithoutOneOnOffer() async throws {
        let kvm = FakeFirmwareKVM()
        let fixture = try await fixture(kvm)
        fixture.connection.firmware = FirmwareStatus(installed: "V1.10.1 release2")

        fixture.actions.updateFirmware()

        #expect(fixture.model.firmwareUpdate == .idle)
        #expect(fixture.model.firmwareUpdateTask == nil)
    }
}
