import Foundation
import Darwin

/// Result of one key-helper run.
public struct KeyHelperResult: Equatable {
    public var status: Int32
    public var output: Data
    public init(status: Int32, output: Data) { self.status = status; self.output = output }
}

/// Runs the key helper with `args`, sending `input` (the password, `set` only) on stdin.
/// Implementations must never put the password on argv or in logs.
public typealias KeyHelperRunner = (_ args: [String], _ input: Data?) -> KeyHelperResult

/// Stores the password through `Contents/Helpers/bleproxlock-keyhelper`, a helper whose binary
/// (and therefore cdhash) never changes between releases, so app updates no longer make the
/// keychain ask for access again. See helper/keyhelper.swift.
public struct HelperPasswordStore: PasswordStore {
    public enum ExitCode {
        public static let ok: Int32 = 0
        public static let notFound: Int32 = 1
        public static let inaccessible: Int32 = 2
        public static let rejected: Int32 = 77
    }

    /// Seconds a single helper run may take before it is killed and treated as inaccessible.
    public static let processTimeout: TimeInterval = 8
    /// Delay before the single retry of a failed (inaccessible / timed out) read.
    public static let retryDelay: TimeInterval = 1

    private let run: KeyHelperRunner
    private let sleep: (TimeInterval) -> Void

    public init(run: @escaping KeyHelperRunner,
                sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.run = run
        self.sleep = sleep
    }

    /// Uses the helper bundled with the running app.
    public init(helperURL: URL = HelperPasswordStore.bundledHelperURL) {
        self.init(run: { args, input in HelperPasswordStore.runProcess(helperURL, args: args, input: input) })
    }

    public static var bundledHelperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/bleproxlock-keyhelper")
    }

    /// Blocking (up to ~2 x processTimeout + retryDelay): call off the Coordinator queue.
    /// An inaccessible / timed-out read is retried once after `retryDelay`.
    public func load() -> PasswordLoad {
        let first = loadOnce()
        guard first == .inaccessible else { return first }
        sleep(Self.retryDelay)
        return loadOnce()
    }

    private func loadOnce() -> PasswordLoad {
        let r = run(["get"], nil)
        switch r.status {
        case ExitCode.ok:
            guard let p = String(data: r.output, encoding: .utf8), !p.isEmpty else { return .inaccessible }
            return .found(p)
        case ExitCode.notFound: return .notFound
        default: return .inaccessible
        }
    }

    public var isRegistered: Bool { run(["exists"], nil).status == ExitCode.ok }

    public func write(_ p: String) throws {
        let r = run(["set"], Data(p.utf8))
        guard r.status == ExitCode.ok else { throw Self.error(r.status) }
    }

    public func clear() throws {
        let r = run(["delete"], nil)
        guard r.status == ExitCode.ok || r.status == ExitCode.notFound else { throw Self.error(r.status) }
    }

    static func error(_ status: Int32) -> NSError {
        NSError(domain: "local.bleproxlock.keyhelper", code: Int(status))
    }

    /// Runs the helper with one end of a socketpair as its stdin and stdout. The helper verifies the
    /// socket creator's audit token (this process), so it refuses callers other than the signed app.
    static func runProcess(_ url: URL, args: [String], input: Data?,
                           timeout: TimeInterval = processTimeout) -> KeyHelperResult {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { return KeyHelperResult(status: -1, output: Data()) }
        let mine = fds[0], theirs = fds[1]
        _ = fcntl(mine, F_SETFD, FD_CLOEXEC)
        var nosig: Int32 = 1
        _ = setsockopt(mine, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
        let process = Process()
        process.executableURL = url
        process.arguments = args
        let child = FileHandle(fileDescriptor: theirs, closeOnDealloc: false)
        process.standardInput = child
        process.standardOutput = child
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            close(mine); close(theirs)
            return KeyHelperResult(status: -1, output: Data())
        }
        close(theirs)
        if let input {
            input.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let n = Darwin.write(mine, raw.baseAddress! + off, raw.count - off)
                    if n < 0 { if errno == EINTR { continue }; break }
                    off += n
                }
            }
        }
        shutdown(mine, SHUT_WR)
        var output = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        while true {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { timedOut = true; break }
            var pfd = pollfd(fd: mine, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, Int32(min(left, 1) * 1000) + 1)
            if pr < 0 { if errno == EINTR { continue }; break }
            if pr == 0 { continue }
            let n = Darwin.read(mine, &buf, buf.count)
            if n > 0 { output.append(buf, count: n) } else if n < 0 && errno == EINTR { continue } else { break }
        }
        close(mine)
        if timedOut {
            process.terminate()
            process.waitUntilExit()
            return KeyHelperResult(status: -1, output: Data())
        }
        process.waitUntilExit()
        let status = process.terminationReason == .exit ? process.terminationStatus : -1
        return KeyHelperResult(status: status, output: status == 0 ? output : Data())
    }
}
