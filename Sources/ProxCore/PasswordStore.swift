import Foundation
import Security

/// Result of a non-interactive password read.
public enum PasswordLoad: Equatable {
    case found(String)
    /// No password is stored.
    case notFound
    /// A password is stored but cannot be read without user interaction (for example the item's
    /// access list no longer trusts this app's signature, or the keychain is locked).
    case inaccessible
}

public protocol PasswordStore {
    /// Must never block on user interaction (no Keychain prompt).
    func load() -> PasswordLoad
    /// Attributes-only existence check; never loads the secret.
    var isRegistered: Bool { get }
    func write(_ p: String) throws
    func clear() throws
}

public extension PasswordStore {
    /// The password, or nil when it is missing or inaccessible.
    func read() -> String? {
        if case .found(let p) = load() { return p }
        return nil
    }
}

/// The Security calls used by `KeychainPasswordStore`, injectable so tests never touch the Keychain.
public struct KeychainAPI {
    public var copyMatching: (_ query: [String: Any]) -> (OSStatus, CFTypeRef?)
    public var add: (_ query: [String: Any]) -> OSStatus
    public var delete: (_ query: [String: Any]) -> OSStatus

    public init(copyMatching: @escaping ([String: Any]) -> (OSStatus, CFTypeRef?),
                add: @escaping ([String: Any]) -> OSStatus,
                delete: @escaping ([String: Any]) -> OSStatus) {
        self.copyMatching = copyMatching
        self.add = add
        self.delete = delete
    }

    public static let system = KeychainAPI(
        copyMatching: { query in
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result)
        },
        add: { SecItemAdd($0 as CFDictionary, nil) },
        delete: { SecItemDelete($0 as CFDictionary) }
    )
}

public struct KeychainPasswordStore: PasswordStore {
    private let service = "BLEProxLock"
    private let account = "mac-login"
    private let api: KeychainAPI

    public init(api: KeychainAPI = .system) { self.api = api }

    /// Non-interactive read: if the Keychain would need to ask the user (for example the item was
    /// created by another build whose signature is not in its access list), report it as
    /// inaccessible instead of showing a prompt that would block the caller.
    public func load() -> PasswordLoad {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        let (status, result) = api.copyMatching(query)
        return Self.classify(status: status, result: result)
    }

    static func classify(status: OSStatus, result: CFTypeRef?) -> PasswordLoad {
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let p = String(data: data, encoding: .utf8) else { return .inaccessible }
            return .found(p)
        case errSecItemNotFound:
            return .notFound
        default:
            // errSecInteractionNotAllowed, errSecAuthFailed, a locked keychain, …
            return .inaccessible
        }
    }

    /// Attributes only (no data load), so it never triggers a Keychain access prompt.
    public var isRegistered: Bool {
        var query = baseQuery
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        let status = api.copyMatching(query).0
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    /// Delete + add (never update), so the new item's access list belongs to the current
    /// code signature and re-registering always restores non-interactive reads.
    public func write(_ p: String) throws {
        try deleteItem()
        var query = baseQuery
        query[kSecValueData as String] = Data(p.utf8)
        try check(api.add(query))
    }

    public func clear() throws {
        try deleteItem()
    }

    private func deleteItem() throws {
        let status = api.delete(baseQuery)
        if status != errSecItemNotFound {
            try check(status)
        }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
