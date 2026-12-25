import Foundation
import Security

/// Where a signed-in session's credentials live between launches.
public protocol CredentialStore: Sendable {
    func load() -> Credentials?
    func save(_ credentials: Credentials) throws
    func clear()
}

public struct KeychainError: Error, Equatable, LocalizedError {
    public let status: OSStatus

    public var errorDescription: String? {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return "Couldn't save your sign-in to the Keychain: \(reason)."
    }
}

/// Keeps credentials in the Keychain, readable after first unlock so background refreshes work.
public struct KeychainCredentialStore: CredentialStore {
    private let service: String
    private let account = "session"

    public init(service: String = "app.cabs.credentials") {
        self.service = service
    }

    public func load() -> Credentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    public func save(_ credentials: Credentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let update = [kSecValueData as String: data] as CFDictionary
        var status = SecItemUpdate(baseQuery as CFDictionary, update)
        if status == errSecItemNotFound {
            var add = baseQuery
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }

    private var baseQuery: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        // The Mac has two keychains; Apple advises the one iOS has (TN3137). It needs a provisioning profile,
        // which debug builds don't have.
        #if os(macOS) && !DEBUG
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }
}

/// For tests and SwiftUI previews.
public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Credentials?

    public init(_ credentials: Credentials? = nil) {
        stored = credentials
    }

    public func load() -> Credentials? {
        lock.withLock { stored }
    }

    public func save(_ credentials: Credentials) throws {
        lock.withLock { stored = credentials }
    }

    public func clear() {
        lock.withLock { stored = nil }
    }
}
