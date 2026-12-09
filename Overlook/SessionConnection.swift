import Foundation
import Network
import Combine

/// One console's connection to one device: which device it is talking to, the HTTP client for it,
/// and the connect and disconnect steps.
///
/// This used to live on `KVMDeviceManager`, which still keeps the list of devices the app knows
/// about. That list is the app's; a connection is a console's. A connect still goes through the
/// catalog, because a device that connects is saved there with its new token.
@MainActor
final class SessionConnection: ObservableObject {
    @Published var connectedDevice: KVMDevice?
    @Published var glkvmClient: GLKVMClient?
    /// The connected KVM's firmware and whether GL.iNet offers a newer release; nil until read
    /// (`WebUISettingsActions.checkFirmware`). The KVM panel shows it, and the gear button and the
    /// menu-bar icon carry an orange dot while an update is offered.
    @Published var firmware: FirmwareStatus?

    private let catalog: KVMDeviceManager
    /// The session's log, handed to the HTTP client so a certificate pinned while signing in is
    /// logged against this session's device. Nil for a connection no session owns.
    private let log: SessionLog?
    /// Whether the device accepts a TCP connection before anything is asked of it.
    private let reach: (KVMDevice) async -> Bool
    /// The HTTP client a connect signs in with.
    private let makeClient: (KVMDevice, SessionLog?) throws -> GLKVMClient
    /// Where a sign-in reads the 1Password item a device is linked to.
    private let onePassword: OnePasswordReading
    private var cancellables = Set<AnyCancellable>()

    /// The catalog's certificate pins, as its credential store is the catalog's: the app's
    /// `DeviceTrustStore.shared`, and a scratch store under a test.
    private var trustStore: DeviceTrustStore { catalog.trustStore }

    /// `reach` and `makeClient` are for tests, which answer the TCP check themselves and hand
    /// back a client whose requests a stub answers. The app passes neither; its client pins
    /// certificates in the catalog's trust store.
    init(
        catalog: KVMDeviceManager,
        log: SessionLog? = nil,
        reach: @escaping (KVMDevice) async -> Bool = { await SessionConnection.isReachable($0) },
        makeClient: ((KVMDevice, SessionLog?) throws -> GLKVMClient)? = nil,
        onePassword: OnePasswordReading = OnePasswordCLI()
    ) {
        self.catalog = catalog
        self.log = log
        self.reach = reach
        self.onePassword = onePassword
        let trustStore = catalog.trustStore
        self.makeClient = makeClient ?? { try GLKVMClient(device: $0, log: $1, trustStore: trustStore) }

        // What is cleared matches what the catalog cleared when it held the connection itself:
        // removing an entry drops only the device, forgetting an address drops the client too.
        catalog.deviceRemovals
            .sink { [weak self] removal in
                guard let self else { return }
                switch removal {
                case .removed(let id):
                    if self.connectedDevice?.id == id {
                        self.connectedDevice = nil
                    }
                case .forgotten(let id, let addresses):
                    if let connected = self.connectedDevice,
                       connected.id == id || addresses.contains(connected.address) {
                        self.connectedDevice = nil
                        self.glkvmClient = nil
                    }
                }
            }
            .store(in: &cancellables)

        // A rename, a changed address list, or this entry becoming part of another device: take
        // the new details and stay connected through the same address.
        catalog.deviceUpdates
            .sink { [weak self] update in
                guard let self, let connected = self.connectedDevice, update.applies(to: connected) else { return }
                self.connectedDevice = update.applied(to: connected)
            }
            .store(in: &cancellables)
    }

    @discardableResult
    func connectToDevice(
        _ device: KVMDevice,
        authToken: String? = nil,
        password: String? = nil,
        user: String = "admin",
        savePassword: Bool = false,
        twoFactorCode: String? = nil
    ) async throws -> KVMDevice {
        // Validate device connection
        guard await reach(device) else {
            throw KVMError.connectionFailed
        }
        
        // Update device auth token if provided
        var finalDevice: KVMDevice
        if let token = authToken {
            var updatedDevice = device
            updatedDevice.authToken = token

            // Update in available devices
            catalog.updateDevice(updatedDevice)

            finalDevice = updatedDevice
        } else {
            finalDevice = device
        }

        guard let client = try? makeClient(finalDevice, log) else {
            throw KVMError.connectionFailed
        }

        trustStore.clearMismatch(host: finalDevice.host, port: finalDevice.port)

        // A password typed for this attempt wins over a saved one.
        let typedPassword = (password?.isEmpty == false) ? password : nil
        // Whether the token was turned down and the session signed in with a password instead.
        var signedInWithPassword = false

        do {
            try await client.authCheck()
        } catch {
            if let mismatch = trustStore.pendingMismatch(host: finalDevice.host, port: finalDevice.port) {
                throw KVMError.certificateChanged(host: mismatch.host, port: mismatch.port, fingerprint: mismatch.actual)
            }
            // Only a genuine rejection from the device means the token is missing or expired.
            // Network and transport failures must not turn into a password prompt.
            guard Self.isAuthRejection(error) else {
                throw error
            }

            // With two-factor sign-in on, the code goes after the password, and a saved password
            // alone cannot sign in: the window asks for the code.
            let twoFactor = await Self.asksForTwoFactorCode(client)

            // Without a typed password, a device linked to a 1Password item signs in with the
            // item's password and, with two-factor on, its current code. When the item cannot be
            // read the connect goes on as if there were no link.
            let fromOnePassword = typedPassword == nil
                ? await readOnePassword(for: finalDevice, withCode: twoFactor && Self.validCode(twoFactorCode) == nil)
                : nil
            let code = Self.validCode(twoFactorCode) ?? Self.validCode(fromOnePassword?.code)

            // Without a typed password fall back to one saved for the device, so an expired token
            // logs back in without a prompt.
            let provided = typedPassword ?? fromOnePassword?.password
            // A password belongs to the device, so one saved under any of its addresses will do.
            let saved = provided == nil ? catalog.savedPassword(for: finalDevice) : nil
            guard let candidate = provided ?? saved?.password else {
                throw twoFactor ? KVMError.twoFactorRequired : KVMError.authenticationFailed
            }
            if twoFactor, code == nil {
                throw KVMError.twoFactorRequired
            }

            do {
                let token = try await client.authLogin(user: user, password: twoFactor ? candidate + (code ?? "") : candidate)
                client.authToken = token

                // Through the catalog's credential store: the login keychain in the app, under
                // the same service and account as always, and memory under the test host.
                if typedPassword != nil, savePassword {
                    catalog.credentials.setPassword(candidate, host: finalDevice.host, port: finalDevice.port)
                }

                var updated = finalDevice
                updated.authToken = token
                catalog.updateDevice(updated)
                finalDevice = updated
                signedInWithPassword = true
            } catch {
                // A wrong password is an auth rejection and re-prompts; anything else is a
                // transport problem and the password may be fine.
                guard Self.isAuthRejection(error) else {
                    throw error
                }
                if twoFactor {
                    // The code may be what was wrong (it changes every 30 seconds), so a saved
                    // password is kept, and the prompt asks for both again.
                    throw KVMError.twoFactorRequired
                }
                if let saved {
                    // Stale saved password: drop it so the operator is re-prompted rather than
                    // looping on it.
                    catalog.credentials.deletePassword(host: saved.address.host, port: saved.address.port)
                }
                throw KVMError.authenticationFailed
            }
        }

        // The device took the token, so the sign-in that saves a password never ran.
        if !signedInWithPassword, let typedPassword, savePassword {
            finalDevice = try await saveTypedPassword(
                typedPassword,
                twoFactorCode: Self.validCode(twoFactorCode),
                user: user,
                client: client,
                device: finalDevice
            )
        }

        let persisted = catalog.persistDevice(finalDevice)
        connectedDevice = persisted
        glkvmClient = client
        return persisted
    }

    /// A password typed with Save on, for a device that still takes the saved token: the sign-in
    /// is skipped, so Save would otherwise do nothing (Manual Connect to a device whose token is
    /// still good, say). The password is checked by signing in with it. Taken, it is saved and
    /// the new token replaces the old one (saved with the device, as any sign-in's is). Turned
    /// down, the connect fails as a wrong password does, so the prompt says so. When the device
    /// cannot be asked, nothing is saved and the connect goes on with the token it has.
    private func saveTypedPassword(
        _ typed: String,
        twoFactorCode: String?,
        user: String,
        client: GLKVMClient,
        device: KVMDevice
    ) async throws -> KVMDevice {
        let twoFactor = await Self.asksForTwoFactorCode(client)
        if twoFactor, twoFactorCode == nil {
            // Checking the password would need a code nobody typed: nothing is saved.
            log?.notice(.device, "Two-factor sign-in is on and no code was typed; not checking or saving the password")
            return device
        }
        let token: String
        do {
            token = try await client.authLogin(user: user, password: twoFactor ? typed + (twoFactorCode ?? "") : typed)
        } catch {
            guard Self.isAuthRejection(error) else {
                log?.warning(.device, "Could not check the typed password (\(error.localizedDescription)); not saving it, and connecting with the saved token")
                return device
            }
            throw KVMError.authenticationFailed
        }
        client.authToken = token
        catalog.credentials.setPassword(typed, host: device.host, port: device.port)
        var updated = device
        updated.authToken = token
        catalog.updateDevice(updated)
        return updated
    }

    /// The password, and the code when `withCode`, from the 1Password item `device` is linked to;
    /// nil when it has none or the item cannot be read (logged).
    private func readOnePassword(for device: KVMDevice, withCode: Bool) async -> OnePasswordCredentials? {
        guard let item = catalog.onePasswordLinks.item(deviceID: device.id) else { return nil }
        do {
            let credentials = try await onePassword.credentials(for: item, withCode: withCode)
            log?.notice(.device, "Signing in with the password\(withCode ? " and code" : "") from 1Password")
            return credentials
        } catch {
            log?.warning(.device, "Could not read the 1Password item: \(error.localizedDescription)")
            return nil
        }
    }

    /// Whether the device has two-factor sign-in on. False when it cannot say (older firmware
    /// without `api/2fa`, or no answer): sign-in then goes on with the password alone, as before.
    static func asksForTwoFactorCode(_ client: GLKVMClient) async -> Bool {
        (try? await client.isTwoFactorEnabled()) ?? false
    }

    /// `code` when it is the 6 digits an authenticator app shows, spaces taken out; else nil.
    static func validCode(_ code: String?) -> String? {
        guard let digits = code?.filter({ !$0.isWhitespace }), digits.count == 6, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else {
            return nil
        }
        return digits
    }

    /// True only when the device itself rejected the credentials or token: an HTTP 401/403, or an
    /// application-level `ok=false` on a 2xx response (how the GL.iNet login endpoint reports a
    /// wrong password). URL/network errors and 5xx responses are not auth rejections.
    static func isAuthRejection(_ error: Error) -> Bool {
        if case GLKVMClient.ClientError.httpError(let statusCode, _) = error {
            return statusCode == 401 || statusCode == 403 || (200...299).contains(statusCode)
        }
        return false
    }

    /// Whether `device` accepts a TCP connection within 5 seconds.
    nonisolated static func isReachable(_ device: KVMDevice) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: UInt16(device.port)) else {
            return false
        }

        final class Flag {
            var value: Bool = false
        }

        let queue = DispatchQueue(label: "com.overlook.validate")
        let connection = NWConnection(host: NWEndpoint.Host(device.host), port: port, using: .tcp)

        return await withCheckedContinuation { continuation in
            let finished = Flag()

            let timeoutWorkItem = DispatchWorkItem {
                if finished.value { return }
                finished.value = true
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: false)
            }

            queue.asyncAfter(deadline: .now() + 5, execute: timeoutWorkItem)

            connection.stateUpdateHandler = { (state: NWConnection.State) in
                switch state {
                case .ready:
                    if finished.value { return }
                    finished.value = true
                    timeoutWorkItem.cancel()
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    continuation.resume(returning: true)
                case .failed, .cancelled:
                    if finished.value { return }
                    finished.value = true
                    timeoutWorkItem.cancel()
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    continuation.resume(returning: false)
                default:
                    break
                }
            }

            connection.start(queue: queue)
        }
    }
    
    func disconnectFromDevice() {
        connectedDevice = nil
        glkvmClient = nil
    }

    /// The certificate mismatch recorded for the connected device's address since its pin last
    /// matched: the device now presents another certificate, and nothing reaches it until the
    /// operator trusts it. Nil when not connected.
    func certificateMismatch() -> DeviceTrustStore.Mismatch? {
        guard let device = connectedDevice else { return nil }
        return trustStore.pendingMismatch(host: device.host, port: device.port)
    }
}
