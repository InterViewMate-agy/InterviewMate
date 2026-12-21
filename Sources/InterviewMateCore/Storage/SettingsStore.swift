import Foundation

/// Thread-safe `UserDefaults`-backed persistence for `AppSettings` with resilient JSON decoding.
public final class SettingsStore: SettingsStoreProtocol, @unchecked Sendable {
    public static let defaultStorageKey = "com.interviewmate.app.settings.v1"

    private let userDefaults: UserDefaults
    private let storageKey: String
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let lock = NSLock()

    public init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = SettingsStore.defaultStorageKey
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
    }

    public func load() -> AppSettings {
        lock.lock()
        defer { lock.unlock() }

        guard let data = userDefaults.data(forKey: storageKey) else {
            return .default
        }
        do {
            return try decoder.decode(AppSettings.self, from: data)
        } catch {
            return .default
        }
    }

    public func save(_ settings: AppSettings) {
        lock.lock()
        defer { lock.unlock() }

        guard let data = try? encoder.encode(settings) else {
            return
        }
        userDefaults.set(data, forKey: storageKey)
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }

        userDefaults.removeObject(forKey: storageKey)
    }
}
