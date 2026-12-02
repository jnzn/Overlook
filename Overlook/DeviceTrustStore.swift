import Foundation
import Security
import CryptoKit

/// Trust-on-first-use certificate pinning for KVM devices.
///
/// KVM devices ship self-signed certificates, so normal trust evaluation fails for them. Rather than
/// accept any certificate — which lets anyone on the network path read the auth token and the input
/// stream — the first certificate seen for a host:port is recorded, and every later connection must
/// present the same one. A certificate that passes normal system trust evaluation (a CA-issued one,
/// or one whose CA you installed) is accepted without pinning.
final class DeviceTrustStore {
    static let shared = DeviceTrustStore()

    enum Decision: Equatable {
        case systemTrusted
        case pinnedMatch
        case pinnedOnFirstUse(fingerprint: String)
        case mismatch(expected: String, actual: String)
        case noCertificate
    }

    struct Mismatch: Equatable {
        let host: String
        let port: Int
        let expected: String
        let actual: String
    }

    private static let defaultsKey = "overlook.trusted_certificates.v1"

    /// Internal so a test can see which defaults the app's store was given.
    let defaults: UserDefaults
    private let lock = NSLock()
    private var pins: [String: String]
    private var mismatches: [String: Mismatch] = [:]

    init(defaults: UserDefaults = AppEnvironment.defaults) {
        self.defaults = defaults
        pins = (defaults.dictionary(forKey: Self.defaultsKey) as? [String: String]) ?? [:]
    }

    static func key(host: String, port: Int) -> String {
        "\(host.lowercased()):\(port)"
    }

    /// Lowercase hex SHA-256 of the pinned leaf certificate, if one is recorded.
    func pinnedFingerprint(host: String, port: Int) -> String? {
        lock.withLock { pins[Self.key(host: host, port: port)] }
    }

    /// The mismatch recorded by the most recent failed evaluation for this host:port, if any.
    func pendingMismatch(host: String, port: Int) -> Mismatch? {
        lock.withLock { mismatches[Self.key(host: host, port: port)] }
    }

    /// Clears a recorded mismatch without touching the pin. Call before a connection attempt so a
    /// stale record from an earlier attempt is not misreported.
    func clearMismatch(host: String, port: Int) {
        let key = Self.key(host: host, port: port)
        lock.withLock { _ = mismatches.removeValue(forKey: key) }
    }

    /// Forgets the pin so the next connection re-pins whatever certificate it sees.
    func reset(host: String, port: Int) {
        let key = Self.key(host: host, port: port)
        lock.withLock {
            pins.removeValue(forKey: key)
            mismatches.removeValue(forKey: key)
            persistLocked()
        }
    }

    /// Pins `fingerprint` for `host:port` unless that address already has a pin of its own; true
    /// when it was pinned. This is how a device's new address is held to the certificate the
    /// device has already shown: a different certificate there is then a mismatch, not a first use.
    @discardableResult
    func adoptPin(_ fingerprint: String, host: String, port: Int) -> Bool {
        let key = Self.key(host: host, port: port)
        return lock.withLock {
            guard pins[key] == nil else { return false }
            pins[key] = fingerprint
            mismatches.removeValue(forKey: key)
            persistLocked()
            return true
        }
    }

    /// `log` is the session's whose connection presented the certificate, so the pin is logged
    /// against its device; nil logs it as the app's.
    func evaluate(_ trust: SecTrust, host: String, port: Int, log: SessionLog? = nil) -> Decision {
        if SecTrustEvaluateWithError(trust, nil) {
            return .systemTrusted
        }

        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            return .noCertificate
        }
        let actual = Self.fingerprint(of: leaf)
        let key = Self.key(host: host, port: port)

        return lock.withLock { () -> Decision in
            if let expected = pins[key] {
                if expected == actual {
                    mismatches.removeValue(forKey: key)
                    return .pinnedMatch
                }
                mismatches[key] = Mismatch(host: host, port: port, expected: expected, actual: actual)
                return .mismatch(expected: expected, actual: actual)
            }
            pins[key] = actual
            mismatches.removeValue(forKey: key)
            persistLocked()
            let message = "Pinned certificate for \(key): \(Self.display(actual))"
            if let log {
                log.info(.device, message)
            } else {
                clog.info(.device, message)
            }
            return .pinnedOnFirstUse(fingerprint: actual)
        }
    }

    /// Resolves a URLSession challenge under this store's policy. Challenges that are not
    /// server-trust challenges get default handling.
    func resolve(_ challenge: URLAuthenticationChallenge, log: SessionLog? = nil) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        return resolve(
            authenticationMethod: space.authenticationMethod,
            serverTrust: space.serverTrust,
            host: space.host,
            port: space.port,
            log: log
        )
    }

    /// The same answer from a challenge's parts. A protection space can't be built with a
    /// `serverTrust` of the caller's own, so this is what tests drive with a `SecTrust`.
    func resolve(
        authenticationMethod: String,
        serverTrust: SecTrust?,
        host: String,
        port: Int,
        log: SessionLog? = nil
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = serverTrust else {
            return (.performDefaultHandling, nil)
        }
        return Self.answer(to: evaluate(trust, host: host, port: port, log: log), trust: trust)
    }

    /// How a challenge is answered for each decision: the trust as the credential when it is
    /// accepted, the challenge cancelled when it is not.
    static func answer(to decision: Decision, trust: SecTrust) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        switch decision {
        case .systemTrusted, .pinnedMatch, .pinnedOnFirstUse:
            return (.useCredential, URLCredential(trust: trust))
        case .mismatch, .noCertificate:
            return (.cancelAuthenticationChallenge, nil)
        }
    }

    static func fingerprint(of certificate: SecCertificate) -> String {
        let der = SecCertificateCopyData(certificate) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    /// "AB:CD:…" form for showing a fingerprint to the user.
    static func display(_ fingerprint: String) -> String {
        var pairs: [String] = []
        var remainder = Substring(fingerprint.uppercased())
        while !remainder.isEmpty {
            pairs.append(String(remainder.prefix(2)))
            remainder = remainder.dropFirst(2)
        }
        return pairs.joined(separator: ":")
    }

    // MARK: Sync between Macs

    /// Every pin, by `key(host:port:)`, for Sync between Macs (`SettingsSync`).
    func allPins() -> [String: String] {
        lock.withLock { pins }
    }

    /// Sync between Macs: pins each of `set` (by `key(host:port:)`) that has no pin here, and
    /// forgets the pins `remove` names unless `inUse` (a saved KVM's address here) has them.
    /// Every other pin stays as it is, so one made on first use while a sync runs is kept.
    ///
    /// A synced pin never replaces this Mac's own, and never takes one away from an address a
    /// saved KVM still uses: whoever can write the sync file (anything running as this user, or
    /// someone with the iCloud account) could otherwise hold an address to a certificate of their
    /// choosing, and the saved password would be sent to it. A KVM whose certificate changed and
    /// was trusted again on the other Mac shows the mismatch here once, as it did there.
    func applySyncedPins(set: [String: String], remove: Set<String>, inUse: Set<String> = []) {
        lock.withLock {
            var changed = false
            for (key, fingerprint) in set where pins[key] == nil {
                pins[key] = fingerprint
                mismatches.removeValue(forKey: key)
                changed = true
            }
            for key in remove where pins[key] != nil && !inUse.contains(key) {
                pins.removeValue(forKey: key)
                mismatches.removeValue(forKey: key)
                changed = true
            }
            if changed {
                persistLocked()
            }
        }
    }

    private func persistLocked() {
        defaults.set(pins, forKey: Self.defaultsKey)
    }
}

/// URLSession delegate that applies a `DeviceTrustStore` to server-trust challenges.
final class DeviceTrustSessionDelegate: NSObject, URLSessionDelegate {
    /// The session whose connection this is, for logging a pin against its device.
    private let log: SessionLog?
    /// Where pins are kept and mismatches recorded: the app's `shared` store unless a caller (a
    /// test, through the catalog) hands in its own.
    private let trustStore: DeviceTrustStore

    init(trustStore: DeviceTrustStore = .shared, log: SessionLog? = nil) {
        self.trustStore = trustStore
        self.log = log
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let (disposition, credential) = trustStore.resolve(challenge, log: log)
        completionHandler(disposition, credential)
    }
}
