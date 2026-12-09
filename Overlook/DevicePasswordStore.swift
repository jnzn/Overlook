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

/// A 1Password item a KVM signs in with: `op://<vault>/<item>`, the vault and item by name or id.
/// Its password field is the KVM's password, and its one-time password, when it has one, the
/// code a KVM with two-factor sign-in asks for.
struct OnePasswordItem: Hashable, Sendable {
    let vault: String
    let item: String

    static let prompt = "op://Vault/Item"

    /// Reads `op://<vault>/<item>`, spaces around it taken off. Nil for anything else, a field
    /// after the item included: the item is named, and the fields are the ones above.
    init?(reference: String) {
        let text = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("op://") else { return nil }
        let parts = text.dropFirst("op://".count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let vault = parts[0].trimmingCharacters(in: .whitespaces)
        let item = parts[1].trimmingCharacters(in: .whitespaces)
        guard !vault.isEmpty, !item.isEmpty else { return nil }
        self.vault = vault
        self.item = item
    }

    var reference: String { "op://\(vault)/\(item)" }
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
    /// Long enough for the operator to answer 1Password's approval prompt.
    static let timeout: TimeInterval = 90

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
        let password: String
        do {
            password = try await Self.run(op, ["read", "\(item.reference)/password"], environment: environment)
        } catch Failure.failed(let message) {
            // DIAGNOSTIC (temporary): what op saw, with its debug output.
            let debug = (try? await Self.run(op, ["whoami", "--debug"], environment: environment)) ?? ""
            var extra = debug
            if extra.isEmpty {
                do { _ = try await Self.run(op, ["whoami", "--debug"], environment: environment) } catch Failure.failed(let m) { extra = m } catch {}
            }
            throw Failure.failed(message + "\n--- op whoami --debug ---\n" + extra)
        }
        guard !password.isEmpty else { throw Failure.failed("the item has no password") }
        var code: String?
        if withCode {
            code = try await Self.run(op, ["item", "get", item.item, "--vault", item.vault, "--otp"], environment: environment)
        }
        return OnePasswordCredentials(password: password, code: code)
    }

    /// Runs `op` with `arguments` in `environment` and returns its output, trimmed.
    private static func run(_ path: String, _ arguments: [String], environment: [String: String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.environment = environment
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.standardInput = FileHandle.nullDevice

            // Set by the timeout before it stops the process, read once the process has ended.
            final class Flag: @unchecked Sendable { var value = false }
            let timedOut = Flag()
            let timeoutItem = DispatchWorkItem {
                guard process.isRunning else { return }
                timedOut.value = true
                process.terminate()
            }
            process.terminationHandler = { process in
                timeoutItem.cancel()
                let out = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let err = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if timedOut.value {
                    continuation.resume(throwing: Failure.timedOut)
                } else if process.terminationStatus == 0 {
                    continuation.resume(returning: out.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    let message = err.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(throwing: Failure.failed(String(message.prefix(4000))))
                }
            }
            do {
                try process.run()
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutItem)
            } catch {
                continuation.resume(throwing: Failure.failed(error.localizedDescription))
            }
        }
    }
}
