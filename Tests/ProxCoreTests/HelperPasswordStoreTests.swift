import XCTest
@testable import ProxCore

/// Fake runner only; never launches the helper or touches the Keychain.
final class HelperPasswordStoreTests: XCTestCase {
    private final class FakeRunner {
        var calls: [(args: [String], input: Data?)] = []
        var result = KeyHelperResult(status: 0, output: Data())
        /// Consumed first, one per call, before falling back to `result`.
        var queued: [KeyHelperResult] = []
        var run: KeyHelperRunner { { args, input in
            self.calls.append((args, input))
            return self.queued.isEmpty ? self.result : self.queued.removeFirst()
        } }
    }

    private func store(_ f: FakeRunner, sleeps: UnsafeMutablePointer<[TimeInterval]>? = nil) -> HelperPasswordStore {
        HelperPasswordStore(run: f.run, sleep: { sleeps?.pointee.append($0) })
    }

    func testLoad_retriesOnceAfterInaccessible_thenSucceeds() {
        let f = FakeRunner()
        var sleeps: [TimeInterval] = []
        f.queued = [KeyHelperResult(status: 2, output: Data()),
                    KeyHelperResult(status: 0, output: Data("test-only-password".utf8))]
        XCTAssertEqual(store(f, sleeps: &sleeps).load(), .found("test-only-password"))
        XCTAssertEqual(f.calls.count, 2)
        XCTAssertEqual(sleeps, [HelperPasswordStore.retryDelay])
        XCTAssertGreaterThanOrEqual(HelperPasswordStore.retryDelay, 1)
        XCTAssertGreaterThanOrEqual(HelperPasswordStore.processTimeout, 5)
    }

    func testLoad_retriesTimeoutOnce_thenReportsInaccessible() {
        let f = FakeRunner()
        var sleeps: [TimeInterval] = []
        f.result = KeyHelperResult(status: -1, output: Data()) // runProcess timeout/failure
        XCTAssertEqual(store(f, sleeps: &sleeps).load(), .inaccessible)
        XCTAssertEqual(f.calls.count, 2)
        XCTAssertEqual(sleeps.count, 1)
    }

    func testLoad_noRetryForFoundOrNotFound() {
        let f = FakeRunner()
        var sleeps: [TimeInterval] = []
        f.result = KeyHelperResult(status: 1, output: Data())
        XCTAssertEqual(store(f, sleeps: &sleeps).load(), .notFound)
        f.result = KeyHelperResult(status: 0, output: Data("x".utf8))
        XCTAssertEqual(store(f, sleeps: &sleeps).load(), .found("x"))
        XCTAssertEqual(f.calls.count, 2)
        XCTAssertTrue(sleeps.isEmpty)
    }

    func testLoad_mapsExitCodes() {
        let f = FakeRunner()
        let s = HelperPasswordStore(run: f.run, sleep: { _ in })
        f.result = KeyHelperResult(status: 0, output: Data("test-only-password".utf8))
        XCTAssertEqual(s.load(), .found("test-only-password"))
        f.result = KeyHelperResult(status: 1, output: Data())
        XCTAssertEqual(s.load(), .notFound)
        for code: Int32 in [2, 64, 77, -1, 9] {
            f.result = KeyHelperResult(status: code, output: Data())
            XCTAssertEqual(s.load(), .inaccessible, "exit \(code)")
        }
        XCTAssertTrue(f.calls.allSatisfy { $0.args == ["get"] && $0.input == nil })
    }

    func testLoad_emptyOrInvalidOutputIsInaccessible() {
        let f = FakeRunner()
        let s = HelperPasswordStore(run: f.run, sleep: { _ in })
        f.result = KeyHelperResult(status: 0, output: Data())
        XCTAssertEqual(s.load(), .inaccessible)
        f.result = KeyHelperResult(status: 0, output: Data([0xff, 0xfe]))
        XCTAssertEqual(s.load(), .inaccessible)
    }

    func testIsRegistered() {
        let f = FakeRunner()
        let s = HelperPasswordStore(run: f.run)
        f.result.status = 0; XCTAssertTrue(s.isRegistered)
        f.result.status = 1; XCTAssertFalse(s.isRegistered)
        f.result.status = 77; XCTAssertFalse(s.isRegistered)
        XCTAssertTrue(f.calls.allSatisfy { $0.args == ["exists"] && $0.input == nil })
    }

    func testWrite_passesPasswordOnStdinNotArgv() throws {
        let f = FakeRunner()
        try HelperPasswordStore(run: f.run).write("test-only-password")
        XCTAssertEqual(f.calls.count, 1)
        XCTAssertEqual(f.calls[0].args, ["set"])
        XCTAssertEqual(f.calls[0].input, Data("test-only-password".utf8))
        XCTAssertFalse(f.calls[0].args.joined().contains("test-only-password"))
    }

    func testWrite_throwsOnFailure() {
        let f = FakeRunner()
        f.result.status = 2
        XCTAssertThrowsError(try HelperPasswordStore(run: f.run).write("x"))
        f.result.status = 77
        XCTAssertThrowsError(try HelperPasswordStore(run: f.run).write("x"))
    }

    func testClear_notFoundIsSuccess() throws {
        let f = FakeRunner()
        let s = HelperPasswordStore(run: f.run)
        f.result.status = 0; try s.clear()
        f.result.status = 1; try s.clear()
        f.result.status = 2; XCTAssertThrowsError(try s.clear())
        XCTAssertTrue(f.calls.allSatisfy { $0.args == ["delete"] && $0.input == nil })
    }

    func testRunProcess_missingHelperIsInaccessible() {
        let s = HelperPasswordStore(helperURL: URL(fileURLWithPath: "/nonexistent/bleproxlock-keyhelper"))
        XCTAssertEqual(s.load(), .inaccessible)
        XCTAssertFalse(s.isRegistered)
    }

    /// The committed helper must reject this test process (not the signed app) without touching the Keychain.
    func testRunProcess_committedHelperRejectsUnsignedCaller() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Helpers/bleproxlock-keyhelper")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: url.path))
        XCTAssertEqual(HelperPasswordStore.runProcess(url, args: ["exists"], input: nil).status, 77)
        XCTAssertEqual(HelperPasswordStore.runProcess(url, args: ["set"], input: Data("x".utf8)).status, 77)
    }
}
