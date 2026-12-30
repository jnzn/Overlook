import Foundation
import Security

/// Keychain-backed storage for saved device passwords, keyed by host:port.
///
/// A saved password is used only to answer a genuine auth rejection from the device (an expired or
/// invalid token). One the device rejects is deleted, so the operator is re-prompted instead of
/// looping on a stale value.
enum DevicePasswordStore {
    private static let service = (Bundle.main.bundleIdentifier ?? "Overlook") + ".kvm-password"

    private static func account(host: String, port: Int) -> String {
        "\(host.lowercased()):\(port)"
    }

    private static func baseQuery(host: String, port: Int) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(host: host, port: port),
        ]
    }

    static func save(_ password: String, host: String, port: Int) {
        let data = Data(password.utf8)
        let query = baseQuery(host: host, port: port)
        let update: [String: Any] = [kSecValueData as String: data]

        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrLabel as String] = "Overlook KVM password (\(account(host: host, port: port)))"
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        if status != errSecSuccess {
            print("Keychain password write failed for \(account(host: host, port: port)): \(status)")
        }
    }

    static func load(host: String, port: Int) -> String? {
        var query = baseQuery(host: host, port: port)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(host: String, port: Int) {
        SecItemDelete(baseQuery(host: host, port: port) as CFDictionary)
    }
}

// MARK: - 1Password

/// A 1Password item a KVM signs in with: `op://<vault>/<item>`, the vault and item by name or id,
/// or the item's id alone (the 26 letters and digits 1Password shows as its UUID). Its password
/// field is the KVM's password, and its one-time password, when it has one, the code a KVM with
/// two-factor sign-in asks for.
struct OnePasswordItem: Hashable, Sendable {
    /// Nil for an item given by id alone, which `op` finds in any vault.
    let vault: String?
    let item: String

    static let prompt = "op://Vault/Item or item UUID"

    /// Reads `op://<vault>/<item>` or an item id, spaces around it taken off. Nil for anything
    /// else, a field after the item included: the item is named, and the fields are the ones above.
    init?(reference: String) {
        let text = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.isItemID(text) {
            vault = nil
            item = text.lowercased()
            return
        }
        guard text.hasPrefix("op://") else { return nil }
        let parts = text.dropFirst("op://".count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let vault = parts[0].trimmingCharacters(in: .whitespaces)
        let item = parts[1].trimmingCharacters(in: .whitespaces)
        guard !vault.isEmpty, !item.isEmpty else { return nil }
        self.vault = vault
        self.item = item
    }

    var reference: String { vault.map { "op://\($0)/\(item)" } ?? item }

    /// The `op item get` arguments that pick out the item.
    var arguments: [String] { [item] + (vault.map { ["--vault", $0] } ?? []) }

    /// A 1Password item id: 26 lowercase letters and digits (upper case read too).
    static func isItemID(_ text: String) -> Bool {
        text.count == 26 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}

/// Which 1Password item each saved KVM signs in with, kept on this Mac and keyed by the KVM's id,
/// as `SlowTypingPreferences` keeps its choice. Only the reference is kept, never a secret.
final class OnePasswordLinks {
    nonisolated static let defaultsKey = "overlook.onepassword_item.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private var links: [String: String] {
        (defaults.dictionary(forKey: Self.defaultsKey) as? [String: String]) ?? [:]
    }

    func item(deviceID: String) -> OnePasswordItem? {
        links[deviceID].flatMap(OnePasswordItem.init(reference:))
    }

    /// Nil takes the link off.
    func setItem(_ item: OnePasswordItem?, deviceID: String) {
        var links = links
        guard links[deviceID] != item?.reference else { return }
        links[deviceID] = item?.reference
        defaults.set(links, forKey: Self.defaultsKey)
    }
}

/// What a 1Password item gave for one sign-in.
struct OnePasswordCredentials: Equatable, Sendable {
    let password: String
    /// The current one-time code; nil when it was not asked for.
    let code: String?
}

/// Where a sign-in reads a 1Password item: the `op` command in the app, a stand-in under a test.
protocol OnePasswordReading: Sendable {
    func credentials(for item: OnePasswordItem, withCode: Bool) async throws -> OnePasswordCredentials
}

/// Reads an item with the 1Password CLI. With a service-account token in the login keychain
/// (`serviceAccountKeychainService`) `op` signs in as that account, and 1Password's app plays no
/// part; without one it goes through the app's CLI integration, which asks the operator to allow
/// Overlook once per launch. Nothing read is cached here.
struct OnePasswordCLI: OnePasswordReading {
    enum Failure: Error, LocalizedError, Equatable {
        case notInstalled
        case failed(String)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .notInstalled: return "The 1Password CLI (op) is not installed"
            case .failed(let message): return "op: \(message)"
            case .timedOut: return "op did not answer in time"
            }
        }
    }

    static let searchPaths = ["/opt/homebrew/bin/op", "/usr/local/bin/op", "/usr/bin/op"]
    /// How long each `op` call gets. Long enough to approve 1Password's prompt when it is seen, and
    /// short enough that a prompt that is missed, or an `op` that hangs, soon gives way to
    /// Overlook's own password prompt.
    static let timeout: TimeInterval = 10

    /// The keychain item (generic password, any account) that holds a service-account token.
    static let serviceAccountKeychainService = (Bundle.main.bundleIdentifier ?? "Overlook") + ".op-service-account"

    /// The service-account token saved for Overlook, if any.
    static func savedServiceAccountToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceAccountKeychainService,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else { return nil }
        return token
    }

    /// The environment `op` runs with: the app's own, with `token` as the service account, or
    /// with none so `op` goes through the 1Password app.
    static func environment(_ base: [String: String], serviceAccountToken token: String?) -> [String: String] {
        var environment = base
        environment["OP_SERVICE_ACCOUNT_TOKEN"] = token
        return environment
    }

    func credentials(for item: OnePasswordItem, withCode: Bool) async throws -> OnePasswordCredentials {
        guard let op = Self.searchPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw Failure.notInstalled
        }
        let environment = Self.environment(ProcessInfo.processInfo.environment, serviceAccountToken: Self.savedServiceAccountToken())
        // The password first: through the app, it is the read that waits for the approval prompt.
        let password = try await Self.run(op, ["item", "get"] + item.arguments + ["--fields", "label=password", "--reveal"], environment: environment)
        guard !password.isEmpty else { throw Failure.failed("the item has no password") }
        var code: String?
        if withCode {
            code = try await Self.run(op, ["item", "get"] + item.arguments + ["--otp"], environment: environment)
        }
        return OnePasswordCredentials(password: password, code: code)
    }

    /// Runs `op` with `arguments` in `environment` and returns its output, trimmed.
    private static func run(_ path: String, _ arguments: [String], environment: [String: String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try spawnAndWait(path, arguments, environment: environment) })
            }
        }
    }

    /// `responsibility_spawnattrs_setdisclaim`, looked up at run time: a private call (Terminal and
    /// other apps that start tools use it) that makes the started process responsible for itself.
    /// Without it macOS checks Overlook's permissions for what `op` does, and refuses `op` the
    /// 1Password app's settings in its group container, so `op` finds no accounts. With it the
    /// check is on `op`, which 1Password signs. Nil when the call is not there.
    private typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    private static let disclaim: Disclaim? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else { return nil }
        return unsafeBitCast(symbol, to: Disclaim.self)
    }()

    /// Starts `op` responsible for itself, with standard input from /dev/null and its output and
    /// errors read here, and waits for it; stopped after `timeout`.
    private static func spawnAndWait(_ path: String, _ arguments: [String], environment: [String: String]) throws -> String {
        var outFDs: [Int32] = [-1, -1]
        var errFDs: [Int32] = [-1, -1]
        guard pipe(&outFDs) == 0, pipe(&errFDs) == 0 else { throw Failure.failed("could not make a pipe") }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outFDs[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errFDs[1], 2)
        for fd in outFDs + errFDs { posix_spawn_file_actions_addclose(&actions, fd) }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        _ = disclaim?(&attributes, 1)

        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
        close(outFDs[1])
        close(errFDs[1])
        guard spawned == 0 else {
            close(outFDs[0])
            close(errFDs[0])
            throw Failure.failed(String(cString: strerror(spawned)))
        }

        // Set by the timeout before it stops op, read once op has ended.
        final class Flag: @unchecked Sendable { var value = false }
        let timedOut = Flag()
        let timeoutItem = DispatchWorkItem {
            timedOut.value = true
            kill(pid, SIGTERM)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

        // Both read at once, so neither pipe fills while the other is waited on.
        let errorHandle = FileHandle(fileDescriptor: errFDs[0], closeOnDealloc: true)
        var errorData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errorData = errorHandle.readDataToEndOfFile()
            group.leave()
        }
        let outputData = FileHandle(fileDescriptor: outFDs[0], closeOnDealloc: true).readDataToEndOfFile()
        group.wait()

        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        timeoutItem.cancel()

        let exitedNormally = (status & 0x7f) == 0
        let exitCode = (status >> 8) & 0xff
        if timedOut.value { throw Failure.timedOut }
        guard exitedNormally, exitCode == 0 else {
            let message = (String(data: errorData, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.failed(String(message.prefix(300)))
        }
        return (String(data: outputData, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
