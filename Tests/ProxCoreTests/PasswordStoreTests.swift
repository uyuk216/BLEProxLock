import XCTest
import Security
@testable import ProxCore

/// Uses an injected fake Keychain; never touches the real one.
final class PasswordStoreTests: XCTestCase {
    private final class FakeKeychain {
        var calls: [String] = []
        var copyStatus: OSStatus = errSecSuccess
        var copyResult: CFTypeRef? = Data("test-only-password".utf8) as CFData
        var deleteStatus: OSStatus = errSecSuccess
        var addStatus: OSStatus = errSecSuccess
        var lastCopyQuery: [String: Any] = [:]
        var lastAddQuery: [String: Any] = [:]

        var api: KeychainAPI {
            KeychainAPI(
                copyMatching: { q in self.calls.append("copy"); self.lastCopyQuery = q; return (self.copyStatus, self.copyResult) },
                add: { q in self.calls.append("add"); self.lastAddQuery = q; return self.addStatus },
                delete: { _ in self.calls.append("delete"); return self.deleteStatus })
        }
    }

    func testLoad_found() {
        let k = FakeKeychain()
        XCTAssertEqual(KeychainPasswordStore(api: k.api).load(), .found("test-only-password"))
    }

    func testLoad_neverShowsUI() {
        let k = FakeKeychain()
        _ = KeychainPasswordStore(api: k.api).load()
        XCTAssertEqual(k.lastCopyQuery[kSecUseAuthenticationUI as String] as? String,
                       kSecUseAuthenticationUIFail as String)
    }

    func testLoad_distinguishesNotFoundFromInaccessible() {
        let k = FakeKeychain()
        let store = KeychainPasswordStore(api: k.api)
        k.copyStatus = errSecItemNotFound; k.copyResult = nil
        XCTAssertEqual(store.load(), .notFound)
        XCTAssertNil(store.read())
        for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecNoSuchKeychain] {
            k.copyStatus = status
            XCTAssertEqual(store.load(), .inaccessible, "status \(status)")
        }
    }

    func testWrite_deletesThenAdds_neverUpdates() throws {
        let k = FakeKeychain()
        try KeychainPasswordStore(api: k.api).write("new-test-password")
        XCTAssertEqual(k.calls, ["delete", "add"])
        XCTAssertEqual(k.lastAddQuery[kSecValueData as String] as? Data, Data("new-test-password".utf8))
    }

    func testWrite_whenNothingStored_adds() throws {
        let k = FakeKeychain(); k.deleteStatus = errSecItemNotFound
        try KeychainPasswordStore(api: k.api).write("new-test-password")
        XCTAssertEqual(k.calls, ["delete", "add"])
    }

    func testWrite_deleteFailure_throws_withoutAdding() {
        let k = FakeKeychain(); k.deleteStatus = errSecInteractionNotAllowed
        XCTAssertThrowsError(try KeychainPasswordStore(api: k.api).write("new-test-password"))
        XCTAssertEqual(k.calls, ["delete"])
    }
}
