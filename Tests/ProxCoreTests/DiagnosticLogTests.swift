import XCTest
@testable import ProxCore

final class DiagnosticLogTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("diaglog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func permissions(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testCreatesOwnerOnlyFile() throws {
        let url = dir.appendingPathComponent("test.log")
        DiagnosticLog(url: url).append("hello\n")
        XCTAssertEqual(try permissions(url), 0o600)
        XCTAssertEqual(try String(contentsOf: url), "hello\n")
    }

    func testTightensExistingFile() throws {
        let url = dir.appendingPathComponent("test.log")
        FileManager.default.createFile(atPath: url.path, contents: Data("old\n".utf8), attributes: [.posixPermissions: 0o644])
        DiagnosticLog(url: url).append("new\n")
        XCTAssertEqual(try permissions(url), 0o600)
        XCTAssertEqual(try String(contentsOf: url), "old\nnew\n")
    }

    func testRotatesAtCap() throws {
        let url = dir.appendingPathComponent("test.log")
        let log = DiagnosticLog(url: url, maxBytes: 20)
        log.append("0123456789\n")    // 11 bytes
        log.append("abcdefghij\n")    // would be 22 > 20: rotate first
        XCTAssertEqual(try String(contentsOf: log.rotatedURL), "0123456789\n")
        XCTAssertEqual(try String(contentsOf: url), "abcdefghij\n")
        log.append("ABCDEFGHIJ\n")
        XCTAssertEqual(try String(contentsOf: log.rotatedURL), "abcdefghij\n") // only one rotation kept
        XCTAssertEqual(try permissions(log.rotatedURL), 0o600)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + ".1.1"))
    }

    func testDefaultCapIsOneMegabyte() {
        XCTAssertEqual(DiagnosticLog.defaultMaxBytes, 1_000_000)
    }

    func testShortHash_stableAndOpaque() {
        let h = DiagnosticLog.shortHash("Taro's iPhone")
        XCTAssertEqual(h, DiagnosticLog.shortHash("Taro's iPhone"))
        XCTAssertNotEqual(h, DiagnosticLog.shortHash("Hanako's iPhone"))
        XCTAssertEqual(h.count, 7)
        XCTAssertFalse(h.contains("Taro"))
    }

    func testRedactNetwork_hidesIPsAndMACs() {
        let raw = "gateway 192.168.1.1; ping: 1 packets; arp: ? (192.168.1.1) at a4:5e:60:1:2:ff on en0"
        let out = DiagnosticLog.redactNetwork(raw)
        XCTAssertFalse(out.contains("192.168"))
        XCTAssertFalse(out.contains("a4:5e"))
        XCTAssertTrue(out.contains("gateway #"))
        XCTAssertTrue(out.contains("on en0"))
        XCTAssertEqual(DiagnosticLog.redactNetwork("no default gateway"), "no default gateway")
    }
}
