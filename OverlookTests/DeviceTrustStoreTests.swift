import Foundation
import Security
import Testing
@testable import Overlook

/// Test certificates, made for these tests with Python's `cryptography` and embedded as DER.
/// Both are self-signed RSA 2048 certificates for CN=localhost (SAN DNS:localhost, server auth),
/// valid from 1970 to 1979 as a GLKVM's own certificate is, so nothing trusts either of them today.
enum TestCertificates {
    /// What a KVM presents the first time it is seen.
    static let kvm = Data(base64Encoded: """
        MIIDETCCAfmgAwIBAgICCgEwDQYJKoZIhvcNAQELBQAwFDESMBAGA1UEAwwJbG9jYWxob3N0MB4XDTcwMDEwMTAwMDAwMFoXDTc5\
        MTIzMTIzNTk1OVowFDESMBAGA1UEAwwJbG9jYWxob3N0MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA34hIdhXw9Rbn\
        fbqjxPTVIjQ1EMX02HSK5xN9vwYLgjGAUANeeCwpCrnMMDJJsZdcA8sJoYHV7hC9Q0tJjkfl2Bo+x+JlQEGvAgHh6SaQDmZKj67a\
        ZttUWiZcL+PPQGcRrPmnLGxHa69V4+OS47SSLutc3gWmfDywL10XQbKNeZEYr3G9R3ac03rggEsJWtYlJNBGb9s6Ed61CtLMRbac\
        8YY0J2yDI7/DtyQKpGrjGV3P95YRB9NCevoFYLoE/0kaRs6oC965UVepQ17CrXiuDkLGoItf5Pg11exFj/KfouvpHtajFtV9HD7o\
        ZQYoWG8E19zb5UKMnXX1meObXbKgfwIDAQABo20wazAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB/wQEAwICpDATBgNVHSUEDDAK\
        BggrBgEFBQcDATAUBgNVHREEDTALgglsb2NhbGhvc3QwHQYDVR0OBBYEFHgLwGj8rmP63kDdJxtKfoDn6iwUMA0GCSqGSIb3DQEB\
        CwUAA4IBAQCv9Zuvf3e6SO8cqxr2Wa/b/872qkBeUoV5YQFR8MAsERNgldk6V09skL92pUTv0TliI6G4OPB1nAgPSTroir1koHtk\
        +v1mpeteGGtGYYGOSVJpMgeKYTPUgLRJL/u0WqkSAmZz5IFukDfC5nEpE3NARa0sdZLPjnNiVjHi+4oERYoFVmSCnx583Jek83jR\
        jyxNL1w6OlPR5tpiVcY3tvV0jzQS4LjhW/yZ+B4RCn4CaC5x7ird+fAmdgkYV4NFmB2Hquvcj2+fr6fsWPhv1IxQjND3uM5RFi47\
        1shAxXaZ8WPTUSB2meJ7NFBzuX+c+y50UVnQv3EtXsTMRD1EXSb4
        """)!
    /// SHA-256 of `kvm`'s DER, as `openssl x509 -fingerprint -sha256` gives it.
    static let kvmFingerprint = "9d210b62606c580eac8f2d0a8cee49acb0faf67e047f1ea80a10fab4ee853be7"

    /// The same name and dates under another key: the KVM after a re-flash, or someone in the middle.
    static let other = Data(base64Encoded: """
        MIIDETCCAfmgAwIBAgICCwIwDQYJKoZIhvcNAQELBQAwFDESMBAGA1UEAwwJbG9jYWxob3N0MB4XDTcwMDEwMTAwMDAwMFoXDTc5\
        MTIzMTIzNTk1OVowFDESMBAGA1UEAwwJbG9jYWxob3N0MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAsJYm1Ls04rW7\
        QDzEdV6w3e1UlolyC3QIXUaMX2zo7a7r71l31TZlcfnkol1Qpzhv1nLFm/TOnpw8jwDP0YzMjJ3/NtOJQOr8+rybJkDqKlYue9YR\
        2rRhw/ZDigyETrQlpa1iNThxgDIFLBs2lDDFvR47yzb1A1k0T9fuWvmHoY6BTwB3osdCOlDArVdj8tIXYzVukaQmeaRE5NK7Je0s\
        zle2JmDTvSZSeONZoubRdYypUDzsU97j06utwT77Q5Zp/dafEFN1psXY6FgxwtRzv/osM7RzMGjJ+4tq9Opnwh0oxzyqtzVeJp17\
        aLw9dv8/3T+rdISerWUlPokRbRKctwIDAQABo20wazAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB/wQEAwICpDATBgNVHSUEDDAK\
        BggrBgEFBQcDATAUBgNVHREEDTALgglsb2NhbGhvc3QwHQYDVR0OBBYEFF5uEUiqtVunJtMCiJ1LwMJ5bST7MA0GCSqGSIb3DQEB\
        CwUAA4IBAQBNYheKO3rG5wX8N0bJJMdsaC5Fvty68SvJIuiW1X7jvxETRC64C6U3u8njzUm8qsusGJQOaM93yOG5n8oQ5Z1coDSR\
        ER7dOv5bF+tpAg7dc2EYU1wlJmT+nO7Z2rRJSUq8e3I9w6GTeY5TL9MzEdt19Rjyzrdtt1T8b3vUgc77LqV3NrKdAFD5xnfyLez7\
        rUODvRybwr556Bytz6eEGCQh9Qsisly3nTrPhi5J9v9c9USLuChX4lNH6/3BvrghafTsSxv7TIzQKLkT9UGoAJtY1s+2r557wSNZ\
        SAftqxx2AO3O/ii1tWagVy2R1COWvvPVZPkvQvFYZUkAtHIBa3Tu
        """)!
    static let otherFingerprint = "4b3095e7a792f0d2142ffc719ddbb91de9607f943f50b5e763e2e43962039305"

    /// 1 January 1975, inside both certificates' validity.
    static let midValidity = Date(timeIntervalSince1970: 157_766_400)

    static func certificate(_ der: Data) throws -> SecCertificate {
        try #require(SecCertificateCreateWithData(nil, der as CFData))
    }

    /// `der` as a TLS server for `host` presents it, evaluated with the SSL policy and no network.
    /// Nothing anchors it, so system evaluation fails and the store's pins decide.
    static func presented(_ der: Data, host: String = "localhost") throws -> SecTrust {
        let certificate = try certificate(der)
        var trust: SecTrust?
        #expect(SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess)
        let made = try #require(trust)
        SecTrustSetNetworkFetchAllowed(made, false)
        return made
    }

    /// `der` presented with itself as the trusted anchor and the clock set inside its validity, so
    /// system evaluation passes: a certificate whose CA the operator installed.
    static func systemTrusted(_ der: Data, host: String = "localhost") throws -> SecTrust {
        let trust = try presented(der, host: host)
        let anchor = try certificate(der)
        #expect(SecTrustSetAnchorCertificates(trust, [anchor] as CFArray) == errSecSuccess)
        #expect(SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess)
        #expect(SecTrustSetVerifyDate(trust, midValidity as CFDate) == errSecSuccess)
        return trust
    }
}

/// Trust on first use: the first certificate a host:port presents is pinned, the same one is
/// accepted after that, and any other is refused and kept as a mismatch for the connect to report.
@Suite("Device trust store")
struct DeviceTrustStoreTests {
    let scratch = ScratchDefaults()
    let host = "192.0.2.20"

    private func makeStore() -> DeviceTrustStore {
        DeviceTrustStore(defaults: scratch.defaults)
    }

    private var storedPins: [String: String]? {
        scratch.defaults.dictionary(forKey: "overlook.trusted_certificates.v1") as? [String: String]
    }

    @Test func fingerprintIsTheSHA256OfTheDER() throws {
        #expect(DeviceTrustStore.fingerprint(of: try TestCertificates.certificate(TestCertificates.kvm)) == TestCertificates.kvmFingerprint)
        #expect(DeviceTrustStore.fingerprint(of: try TestCertificates.certificate(TestCertificates.other)) == TestCertificates.otherFingerprint)
    }

    @Test func theTestCertificatesAreNotTrustedBySystemEvaluation() throws {
        // The store's pinning only runs when this fails, as it does for a real GLKVM.
        #expect(!SecTrustEvaluateWithError(try TestCertificates.presented(TestCertificates.kvm), nil))
    }

    @Test func firstSightPinsAndAccepts() throws {
        let store = makeStore()

        let decision = store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)

        #expect(decision == .pinnedOnFirstUse(fingerprint: TestCertificates.kvmFingerprint))
        #expect(store.pinnedFingerprint(host: host, port: 443) == TestCertificates.kvmFingerprint)
        #expect(store.pendingMismatch(host: host, port: 443) == nil)
    }

    @Test func theSameCertificateLaterIsAccepted() throws {
        let store = makeStore()
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)

        let decision = store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)

        #expect(decision == .pinnedMatch)
        #expect(store.pinnedFingerprint(host: host, port: 443) == TestCertificates.kvmFingerprint)
    }

    @Test func anAdoptedPinMakesAnotherCertificateAMismatchOnFirstUse() throws {
        // A device's new address, given the device's pin: whatever answers there first is not
        // simply trusted.
        let store = makeStore()
        #expect(store.adoptPin(TestCertificates.kvmFingerprint, host: host, port: 443))

        let decision = store.evaluate(try TestCertificates.presented(TestCertificates.other), host: host, port: 443)

        #expect(decision == .mismatch(expected: TestCertificates.kvmFingerprint, actual: TestCertificates.otherFingerprint))
        #expect(store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443) == .pinnedMatch)
        #expect(storedPins?["\(host):443"] == TestCertificates.kvmFingerprint)
    }

    @Test func adoptingDoesNotReplaceAnAddresssOwnPin() throws {
        let store = makeStore()
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)

        #expect(store.adoptPin(TestCertificates.otherFingerprint, host: host, port: 443) == false)

        #expect(store.pinnedFingerprint(host: host, port: 443) == TestCertificates.kvmFingerprint)
    }

    @Test func aDifferentCertificateIsRejectedAndKeptAsAMismatch() throws {
        let store = makeStore()
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)

        let decision = store.evaluate(try TestCertificates.presented(TestCertificates.other), host: host, port: 443)

        #expect(decision == .mismatch(expected: TestCertificates.kvmFingerprint, actual: TestCertificates.otherFingerprint))
        #expect(store.pendingMismatch(host: host, port: 443) == DeviceTrustStore.Mismatch(
            host: host,
            port: 443,
            expected: TestCertificates.kvmFingerprint,
            actual: TestCertificates.otherFingerprint
        ))
        // The pin is not replaced by what was presented.
        #expect(store.pinnedFingerprint(host: host, port: 443) == TestCertificates.kvmFingerprint)
    }

    @Test func clearingAMismatchKeepsThePin() throws {
        let store = makeStore()
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.other), host: host, port: 443)

        store.clearMismatch(host: host, port: 443)

        #expect(store.pendingMismatch(host: host, port: 443) == nil)
        #expect(store.pinnedFingerprint(host: host, port: 443) == TestCertificates.kvmFingerprint)
        // The other certificate is still refused.
        #expect(store.evaluate(try TestCertificates.presented(TestCertificates.other), host: host, port: 443)
            == .mismatch(expected: TestCertificates.kvmFingerprint, actual: TestCertificates.otherFingerprint))
    }

    @Test func thePinnedCertificateAfterAMismatchClearsIt() throws {
        let store = makeStore()
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.other), host: host, port: 443)

        #expect(store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443) == .pinnedMatch)
        #expect(store.pendingMismatch(host: host, port: 443) == nil)
    }

    @Test func resetForgetsThePinSoTheNextCertificateIsPinned() throws {
        let store = makeStore()
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.other), host: host, port: 443)

        store.reset(host: host, port: 443)

        #expect(store.pinnedFingerprint(host: host, port: 443) == nil)
        #expect(store.pendingMismatch(host: host, port: 443) == nil)
        #expect(storedPins == [:])
        #expect(store.evaluate(try TestCertificates.presented(TestCertificates.other), host: host, port: 443)
            == .pinnedOnFirstUse(fingerprint: TestCertificates.otherFingerprint))
    }

    @Test func pinsAreKeptInTheGivenDefaults() throws {
        _ = makeStore().evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)

        #expect(storedPins == ["\(host):443": TestCertificates.kvmFingerprint])

        let reloaded = makeStore()
        #expect(reloaded.pinnedFingerprint(host: host, port: 443) == TestCertificates.kvmFingerprint)
        #expect(reloaded.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443) == .pinnedMatch)
        #expect(reloaded.evaluate(try TestCertificates.presented(TestCertificates.other), host: host, port: 443)
            == .mismatch(expected: TestCertificates.kvmFingerprint, actual: TestCertificates.otherFingerprint))
    }

    @Test func aMismatchIsNotKeptAcrossALaunch() throws {
        let store = makeStore()
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.other), host: host, port: 443)

        let reloaded = makeStore()

        #expect(reloaded.pendingMismatch(host: host, port: 443) == nil)
        #expect(reloaded.pinnedFingerprint(host: host, port: 443) == TestCertificates.kvmFingerprint)
    }

    @Test func pinsArePerHostAndPort() throws {
        let store = makeStore()
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)

        // Another port, and another host, each pin their own certificate.
        #expect(store.evaluate(try TestCertificates.presented(TestCertificates.other), host: host, port: 8443)
            == .pinnedOnFirstUse(fingerprint: TestCertificates.otherFingerprint))
        #expect(store.evaluate(try TestCertificates.presented(TestCertificates.other), host: "192.0.2.21", port: 443)
            == .pinnedOnFirstUse(fingerprint: TestCertificates.otherFingerprint))

        #expect(store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443) == .pinnedMatch)
        #expect(store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 8443)
            == .mismatch(expected: TestCertificates.otherFingerprint, actual: TestCertificates.kvmFingerprint))
        // The mismatch on 8443 is recorded there only.
        #expect(store.pendingMismatch(host: host, port: 8443) != nil)
        #expect(store.pendingMismatch(host: host, port: 443) == nil)
        #expect(storedPins == [
            "\(host):443": TestCertificates.kvmFingerprint,
            "\(host):8443": TestCertificates.otherFingerprint,
            "192.0.2.21:443": TestCertificates.otherFingerprint,
        ])
    }

    @Test func hostNamesAreMatchedWithoutCase() throws {
        let store = makeStore()
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: "MDesktopKVM", port: 443)

        #expect(store.pinnedFingerprint(host: "mdesktopkvm", port: 443) == TestCertificates.kvmFingerprint)
        #expect(store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: "mdesktopkvm", port: 443) == .pinnedMatch)
        #expect(storedPins == ["mdesktopkvm:443": TestCertificates.kvmFingerprint])
    }

    @Test func aStoreOfItsOwnLeavesTheAppsStoreAlone() throws {
        let host = "trust-\(UUID().uuidString.lowercased()).invalid"
        _ = makeStore().evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)

        #expect(DeviceTrustStore.shared.pinnedFingerprint(host: host, port: 443) == nil)
    }

    // MARK: - System trust

    // Least certain of these tests on a new macOS: they rely on a self-signed leaf being accepted
    // as its own anchor under the SSL policy with the verify date moved into 1975.

    @Test func aCertificateTheSystemTrustsIsAcceptedWithoutAPin() throws {
        let store = makeStore()

        let decision = store.evaluate(try TestCertificates.systemTrusted(TestCertificates.kvm), host: host, port: 443)

        #expect(decision == .systemTrusted)
        #expect(store.pinnedFingerprint(host: host, port: 443) == nil)
        #expect(storedPins == nil)
    }

    @Test func systemTrustWinsOverAPinForAnotherCertificate() throws {
        let store = makeStore()
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.other), host: host, port: 443)

        let decision = store.evaluate(try TestCertificates.systemTrusted(TestCertificates.kvm), host: host, port: 443)

        #expect(decision == .systemTrusted)
        #expect(store.pendingMismatch(host: host, port: 443) == nil)
        #expect(store.pinnedFingerprint(host: host, port: 443) == TestCertificates.otherFingerprint)
    }

    // MARK: - Answering a challenge

    @Test func aServerTrustChallengeIsAnsweredWithTheTrustWhenAccepted() throws {
        let store = makeStore()

        let first = store.resolve(
            authenticationMethod: NSURLAuthenticationMethodServerTrust,
            serverTrust: try TestCertificates.presented(TestCertificates.kvm),
            host: host,
            port: 443
        )
        let again = store.resolve(
            authenticationMethod: NSURLAuthenticationMethodServerTrust,
            serverTrust: try TestCertificates.presented(TestCertificates.kvm),
            host: host,
            port: 443
        )

        #expect(first.0 == .useCredential)
        #expect(first.1 != nil)
        #expect(again.0 == .useCredential)
        #expect(again.1 != nil)
    }

    @Test func aServerTrustChallengeWithAnotherCertificateIsCancelled() throws {
        let store = makeStore()
        _ = store.evaluate(try TestCertificates.presented(TestCertificates.kvm), host: host, port: 443)

        let answer = store.resolve(
            authenticationMethod: NSURLAuthenticationMethodServerTrust,
            serverTrust: try TestCertificates.presented(TestCertificates.other),
            host: host,
            port: 443
        )

        #expect(answer.0 == .cancelAuthenticationChallenge)
        #expect(answer.1 == nil)
        #expect(store.pendingMismatch(host: host, port: 443)?.actual == TestCertificates.otherFingerprint)
    }

    @Test(arguments: [
        NSURLAuthenticationMethodHTTPBasic,
        NSURLAuthenticationMethodHTTPDigest,
        NSURLAuthenticationMethodClientCertificate,
        NSURLAuthenticationMethodDefault,
    ])
    func otherChallengesGetDefaultHandling(method: String) throws {
        let store = makeStore()

        let answer = store.resolve(
            authenticationMethod: method,
            serverTrust: try TestCertificates.presented(TestCertificates.kvm),
            host: host,
            port: 443
        )

        #expect(answer.0 == .performDefaultHandling)
        #expect(answer.1 == nil)
        #expect(store.pinnedFingerprint(host: host, port: 443) == nil)
    }

    @Test func aServerTrustChallengeWithNoTrustGetsDefaultHandling() {
        let store = makeStore()

        let answer = store.resolve(authenticationMethod: NSURLAuthenticationMethodServerTrust, serverTrust: nil, host: host, port: 443)

        #expect(answer.0 == .performDefaultHandling)
        #expect(answer.1 == nil)
        #expect(storedPins == nil)
    }

    @Test func eachDecisionIsAnsweredAsAcceptedOrCancelled() throws {
        let trust = try TestCertificates.presented(TestCertificates.kvm)
        let accepted: [DeviceTrustStore.Decision] = [.systemTrusted, .pinnedMatch, .pinnedOnFirstUse(fingerprint: "aa")]
        let refused: [DeviceTrustStore.Decision] = [.mismatch(expected: "aa", actual: "bb"), .noCertificate]

        for decision in accepted {
            let answer = DeviceTrustStore.answer(to: decision, trust: trust)
            #expect(answer.0 == .useCredential, "\(decision)")
            #expect(answer.1 != nil, "\(decision)")
        }
        for decision in refused {
            let answer = DeviceTrustStore.answer(to: decision, trust: trust)
            #expect(answer.0 == .cancelAuthenticationChallenge, "\(decision)")
            #expect(answer.1 == nil, "\(decision)")
        }
    }
}

/// The URLSession delegate hands each challenge to its own trust store. URLSession's challenges
/// can be built for any method, but a server-trust one can't be given a `SecTrust` from outside,
/// so the store's `resolve(authenticationMethod:…)` covers that half.
@Suite("Device trust session delegate")
struct DeviceTrustSessionDelegateTests {
    let scratch = ScratchDefaults()

    /// A challenge's sender, which the delegate never calls: it answers through the handler.
    final class UnusedSender: NSObject, URLAuthenticationChallengeSender {
        func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
        func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
        func cancel(_ challenge: URLAuthenticationChallenge) {}
    }

    private func challenge(method: String, host: String = "192.0.2.30", port: Int = 443) -> URLAuthenticationChallenge {
        URLAuthenticationChallenge(
            protectionSpace: URLProtectionSpace(host: host, port: port, protocol: NSURLProtectionSpaceHTTPS, realm: nil, authenticationMethod: method),
            proposedCredential: nil,
            previousFailureCount: 0,
            failureResponse: nil,
            error: nil,
            sender: UnusedSender()
        )
    }

    /// What the delegate answered `challenge` with.
    private func answer(_ challenge: URLAuthenticationChallenge, store: DeviceTrustStore) -> (URLSession.AuthChallengeDisposition, URLCredential?)? {
        let delegate = DeviceTrustSessionDelegate(trustStore: store, log: nil)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var answered: (URLSession.AuthChallengeDisposition, URLCredential?)?
        delegate.urlSession(session, didReceive: challenge) { disposition, credential in
            answered = (disposition, credential)
        }
        return answered
    }

    @Test func aBasicAuthChallengeGetsDefaultHandling() throws {
        let store = DeviceTrustStore(defaults: scratch.defaults)

        let answered = try #require(answer(challenge(method: NSURLAuthenticationMethodHTTPBasic), store: store))

        #expect(answered.0 == .performDefaultHandling)
        #expect(answered.1 == nil)
        #expect(store.pinnedFingerprint(host: "192.0.2.30", port: 443) == nil)
    }

    @Test func aServerTrustChallengeWithoutATrustGetsDefaultHandling() throws {
        // A protection space built outside URLSession has no `serverTrust`; nothing is pinned.
        let store = DeviceTrustStore(defaults: scratch.defaults)
        let made = challenge(method: NSURLAuthenticationMethodServerTrust)
        #expect(made.protectionSpace.serverTrust == nil)

        let answered = try #require(answer(made, store: store))

        #expect(answered.0 == .performDefaultHandling)
        #expect(store.pinnedFingerprint(host: "192.0.2.30", port: 443) == nil)
        #expect(scratch.defaults.dictionary(forKey: "overlook.trusted_certificates.v1") == nil)
    }

    @Test func aChallengeIsAnsweredFromItsProtectionSpace() {
        let store = DeviceTrustStore(defaults: scratch.defaults)
        let answered = store.resolve(challenge(method: NSURLAuthenticationMethodClientCertificate))
        #expect(answered.0 == .performDefaultHandling)
        #expect(answered.1 == nil)
    }
}
