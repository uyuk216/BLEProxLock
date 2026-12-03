// bleproxlock-keyhelper: the only code that touches the BLEProxLock login-keychain item.
//
// Why it exists: the app is signed with a self-signed certificate (no Team ID), so the keychain
// pins items to the creator's cdhash. Every app update has a new cdhash and macOS asked for access
// again. This helper is built ONCE (scripts/build-keyhelper.sh), committed as a signed binary at
// Resources/Helpers/bleproxlock-keyhelper, and copied into each app build unchanged, so its cdhash
// (and the item's access list) never change. DO NOT rebuild it for a release.
//
// Usage: bleproxlock-keyhelper exists|get|set|delete
//   The caller must pass one end of a socketpair(AF_UNIX, SOCK_STREAM) as stdin AND stdout.
//   get: writes the password (UTF-8, no newline) to stdout.  set: reads the password from stdin.
// Exit: 0 ok, 1 not found, 2 inaccessible / error, 64 usage, 77 caller rejected.
//
// Caller check: the audit token of the socket's creator (LOCAL_PEERTOKEN) must belong to our parent
// process and satisfy the requirement below. The audit token includes the pid version, which changes
// on exec, so a process that spawns the helper and then execs the real app is rejected.
import Foundation
import Security

let service = "BLEProxLock"
let account = "mac-login-v2"
let callerRequirement = #"identifier "local.bleproxlock.app" and certificate leaf = H"e260fe369121dbae9e8fdac06b21da3fb4e76299""#

enum Exit: Int32 { case ok = 0, notFound = 1, inaccessible = 2, usage = 64, rejected = 77 }
func finish(_ e: Exit) -> Never { exit(e.rawValue) }

func activeService() -> String {
#if KEYHELPER_TEST
    // Debug/test build only (scripts/test-keyhelper.sh). Never compiled into the committed binary.
    let env = ProcessInfo.processInfo.environment
    if env["BLEPROXLOCK_KEYHELPER_TEST"] == "1", let s = env["BLEPROXLOCK_KEYHELPER_SERVICE"], !s.isEmpty, s != service { return s }
    FileHandle.standardError.write(Data("test build requires BLEPROXLOCK_KEYHELPER_TEST=1 and a throwaway BLEPROXLOCK_KEYHELPER_SERVICE\n".utf8))
    finish(.usage)
#else
    return service
#endif
}

func callerAccepted() -> Bool {
#if KEYHELPER_TEST
    return true  // test build only: no caller check
#else
    var st = stat()
    guard fstat(0, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK else { return false }
    var token = audit_token_t()
    var len = socklen_t(MemoryLayout<audit_token_t>.size)
    guard getsockopt(0, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &len) == 0,
          len == socklen_t(MemoryLayout<audit_token_t>.size) else { return false }
    let ppid = getppid()
    guard ppid > 1, pid_t(bitPattern: token.val.5) == ppid else { return false }
    let tokenData = withUnsafeBytes(of: &token) { Data($0) }
    var code: SecCode?
    guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: tokenData] as CFDictionary, [], &code) == errSecSuccess,
          let code else { return false }
    var req: SecRequirement?
    guard SecRequirementCreateWithString(callerRequirement as CFString, [], &req) == errSecSuccess, let req else { return false }
    return SecCodeCheckValidity(code, [], req) == errSecSuccess && getppid() == ppid
#endif
}

func baseQuery(_ svc: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: svc,
     kSecAttrAccount as String: account]
}

func classify(_ status: OSStatus) -> Exit {
    switch status {
    case errSecSuccess: return .ok
    case errSecItemNotFound: return .notFound
    default: return .inaccessible
    }
}

func readAllStdin() -> Data {
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while true {
        let n = read(0, &buf, buf.count)
        if n > 0 { data.append(buf, count: n); if data.count > 65536 { return Data() } }
        else if n == 0 || errno != EINTR { break }
    }
    return data
}

let args = CommandLine.arguments
guard args.count == 2, ["exists", "get", "set", "delete"].contains(args[1]) else { finish(.usage) }
guard callerAccepted() else { finish(.rejected) }
let svc = activeService()

switch args[1] {
case "exists":
    var q = baseQuery(svc)
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
    let status = SecItemCopyMatching(q as CFDictionary, nil)
    finish(status == errSecInteractionNotAllowed ? .ok : classify(status))
case "get":
    var q = baseQuery(svc)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
    var result: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    guard status == errSecSuccess else { finish(classify(status)) }
    guard let data = result as? Data, String(data: data, encoding: .utf8) != nil else { finish(.inaccessible) }
    let ok = data.withUnsafeBytes { raw -> Bool in
        var off = 0
        while off < raw.count {
            let n = write(1, raw.baseAddress! + off, raw.count - off)
            if n < 0 { if errno == EINTR { continue }; return false }
            off += n
        }
        return true
    }
    finish(ok ? .ok : .inaccessible)
case "set":
    let data = readAllStdin()
    guard !data.isEmpty, String(data: data, encoding: .utf8) != nil else { finish(.usage) }
    let del = SecItemDelete(baseQuery(svc) as CFDictionary)
    guard del == errSecSuccess || del == errSecItemNotFound else { finish(.inaccessible) }
    // Access list: only this helper (nil = the calling executable) may read without a prompt.
    var trusted: SecTrustedApplication?
    var access: SecAccess?
    guard SecTrustedApplicationCreateFromPath(nil, &trusted) == errSecSuccess, let trusted,
          SecAccessCreate("BLEProxLock" as CFString, [trusted] as CFArray, &access) == errSecSuccess, let access
    else { finish(.inaccessible) }
    var q = baseQuery(svc)
    q[kSecValueData as String] = data
    q[kSecAttrAccess as String] = access
    q[kSecAttrLabel as String] = "BLEProxLock"
    finish(SecItemAdd(q as CFDictionary, nil) == errSecSuccess ? .ok : .inaccessible)
case "delete":
    finish(classify(SecItemDelete(baseQuery(svc) as CFDictionary)))
default:
    finish(.usage)
}
