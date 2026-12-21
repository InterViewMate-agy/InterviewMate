import Foundation
import Security

/// Scrubs raw or URL-encoded API keys and known Google/Gemini key patterns from diagnostic strings.
public enum SecretRedactor: Sendable {
    private static let keyPatternRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:AIza[0-9A-Za-z_\-]{16,}|AQ\.[0-9A-Za-z_\-\.]{16,})"#,
        options: []
    )

    public static func redact(_ text: String, apiKey: String) -> String {
        var output = text
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            output = output.replacingOccurrences(of: trimmedKey, with: "[REDACTED]")
            if let encodedKey = trimmedKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               encodedKey != trimmedKey {
                output = output.replacingOccurrences(of: encodedKey, with: "[REDACTED]")
            }
        }
        if let regex = keyPatternRegex {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = regex.stringByReplacingMatches(in: output, options: [], range: range, withTemplate: "[REDACTED]")
        }
        return output
    }
}

public enum SecretStoreError: Error, LocalizedError, Sendable, Equatable {
    case encodingFailed
    case keychainFailure(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "Failed to encode secret payload as UTF-8."
        case .keychainFailure(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain operation failed (\(status)): \(message)"
            }
            return "Keychain operation failed with OSStatus \(status)."
        }
    }
}

/// Low-level abstraction around macOS Security.framework Keychain queries
/// so `KeychainSecretStore` logic can be unit-tested deterministically without mutating the user's login Keychain.
public protocol KeychainBackendProtocol: Sendable {
    func copyMatching(service: String, account: String) -> (status: OSStatus, data: Data?)
    func update(service: String, account: String, data: Data) -> OSStatus
    func add(service: String, account: String, data: Data) -> OSStatus
    func delete(service: String, account: String) -> OSStatus
}

/// Concrete macOS legacy login Keychain backend compatible with ad-hoc signed macOS apps.
/// Deliberately avoids `kSecUseDataProtectionKeychain` (which requires a provisioning profile / Apple Team ID),
/// while pinning items to `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and `kSecAttrSynchronizable = false`.
public struct SystemKeychainBackend: KeychainBackendProtocol, Sendable {
    public init() {}

    public func copyMatching(service: String, account: String) -> (status: OSStatus, data: Data?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }

    public func update(service: String, account: String, data: Data) -> OSStatus {
        // Keep search query scoped to service/account so legacy items upgrade seamlessly on next save.
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
        return SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    public func add(service: String, account: String, data: Data) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
        return SecItemAdd(query as CFDictionary, nil)
    }

    public func delete(service: String, account: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        return SecItemDelete(query as CFDictionary)
    }
}

/// Legacy login Keychain secret store compatible with ad-hoc signed macOS apps.
/// Automatically falls back to the `GEMINI_API_KEY` environment variable when Keychain has no stored key.
public final class KeychainSecretStore: SecretStoreProtocol, @unchecked Sendable {
    public static let defaultService = "com.interviewmate.app"
    public static let defaultAccount = "gemini-api-key"
    public static let defaultEnvironmentKey = "GEMINI_API_KEY"

    private let service: String
    private let account: String
    private let environmentKey: String
    private let environmentLookup: @Sendable (String) -> String?
    private let backend: any KeychainBackendProtocol
    private let lock = NSLock()

    public init(
        service: String = KeychainSecretStore.defaultService,
        account: String = KeychainSecretStore.defaultAccount,
        environmentKey: String = KeychainSecretStore.defaultEnvironmentKey,
        environmentLookup: @escaping @Sendable (String) -> String? = { ProcessInfo.processInfo.environment[$0] },
        backend: any KeychainBackendProtocol = SystemKeychainBackend()
    ) {
        self.service = service
        self.account = account
        self.environmentKey = environmentKey
        self.environmentLookup = environmentLookup
        self.backend = backend
    }

    public func saveAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try deleteAPIKey()
            return
        }
        guard let encoded = trimmed.data(using: .utf8) else {
            throw SecretStoreError.encodingFailed
        }

        lock.lock()
        defer { lock.unlock() }

        let updateStatus = backend.update(service: service, account: account, data: encoded)
        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus == errSecItemNotFound {
            let addStatus = backend.add(service: service, account: account, data: encoded)
            guard addStatus == errSecSuccess else {
                throw SecretStoreError.keychainFailure(addStatus)
            }
            return
        }

        throw SecretStoreError.keychainFailure(updateStatus)
    }

    public func loadAPIKey() throws -> String? {
        lock.lock()
        defer { lock.unlock() }

        let (status, data) = backend.copyMatching(service: service, account: account)

        switch status {
        case errSecSuccess:
            if let data,
               let decoded = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !decoded.isEmpty {
                return decoded
            }
            return fallbackEnvironmentKey()

        case errSecItemNotFound:
            return fallbackEnvironmentKey()

        case errSecInteractionNotAllowed, errSecNotAvailable, errSecNoSuchKeychain:
            if let envKey = fallbackEnvironmentKey() {
                return envKey
            }
            throw SecretStoreError.keychainFailure(status)

        default:
            throw SecretStoreError.keychainFailure(status)
        }
    }

    public func deleteAPIKey() throws {
        lock.lock()
        defer { lock.unlock() }

        let status = backend.delete(service: service, account: account)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.keychainFailure(status)
        }
    }

    private func fallbackEnvironmentKey() -> String? {
        guard let raw = environmentLookup(environmentKey) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Thread-safe in-memory secret store for tests and ephemeral previews.
public final class InMemorySecretStore: SecretStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var storedKey: String?
    private let environmentFallback: (@Sendable () -> String?)?

    public init(
        initialKey: String? = nil,
        environmentFallback: (@Sendable () -> String?)? = nil
    ) {
        let trimmed = initialKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.storedKey = (trimmed?.isEmpty == false) ? trimmed : nil
        self.environmentFallback = environmentFallback
    }

    public func saveAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        defer { lock.unlock() }
        storedKey = trimmed.isEmpty ? nil : trimmed
    }

    public func loadAPIKey() throws -> String? {
        lock.lock()
        let current = storedKey
        lock.unlock()
        if let current, !current.isEmpty {
            return current
        }
        if let fallback = environmentFallback?()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fallback.isEmpty {
            return fallback
        }
        return nil
    }

    public func deleteAPIKey() throws {
        lock.lock()
        defer { lock.unlock() }
        storedKey = nil
    }
}
