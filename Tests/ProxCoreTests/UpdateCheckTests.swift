import Foundation
import XCTest
@testable import ProxCore

final class UpdateCheckTests: XCTestCase {
    func test_version_parsing() {
        XCTAssertEqual(ReleaseVersion("v1.2.3"), ReleaseVersion(major: 1, minor: 2, patch: 3))
        XCTAssertEqual(ReleaseVersion("0.1.0"), ReleaseVersion(major: 0, minor: 1, patch: 0))
        XCTAssertEqual(ReleaseVersion(" v10.20.30\n"), ReleaseVersion(major: 10, minor: 20, patch: 30))
        for bad in ["", "v", "1.2", "1.2.3.4", "v1.2.3-beta.1", "1.2.3+5", "va.b.c", "1..3", "-1.2.3", "v1.2.x", "latest", "１.２.３"] {
            XCTAssertNil(ReleaseVersion(bad), bad)
        }
    }

    func test_version_ordering() {
        XCTAssertLessThan(ReleaseVersion("0.1.0")!, ReleaseVersion("0.1.1")!)
        XCTAssertLessThan(ReleaseVersion("0.9.9")!, ReleaseVersion("0.10.0")!)
        XCTAssertLessThan(ReleaseVersion("1.9.0")!, ReleaseVersion("2.0.0")!)
        XCTAssertFalse(ReleaseVersion("1.0.0")! < ReleaseVersion("1.0.0")!)
    }

    private func release(_ tag: String, assets: [String]? = nil, prerelease: Bool = false, body: String = "notes") -> GitHubRelease {
        let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let names = assets ?? ["BLEProxLock-\(v).zip", "BLEProxLock-\(v).zip.sha256"]
        return GitHubRelease(tagName: tag, body: body, prerelease: prerelease,
                             assets: names.map { .init(name: $0, browserDownloadURL: URL(string: "https://example.com/\($0)")!) })
    }

    func test_evaluate_offersNewerRelease() {
        let u = UpdateCheck.evaluate(release("v0.2.0"), currentVersion: "0.1.0")
        XCTAssertEqual(u?.version, ReleaseVersion("0.2.0"))
        XCTAssertEqual(u?.zipURL.lastPathComponent, "BLEProxLock-0.2.0.zip")
        XCTAssertEqual(u?.shaURL.lastPathComponent, "BLEProxLock-0.2.0.zip.sha256")
    }

    func test_evaluate_ignoresSameOlderPrereleaseGarbageSkippedAndMissingAssets() {
        XCTAssertNil(UpdateCheck.evaluate(release("v0.1.0"), currentVersion: "0.1.0"))
        XCTAssertNil(UpdateCheck.evaluate(release("v0.0.9"), currentVersion: "0.1.0"))
        XCTAssertNil(UpdateCheck.evaluate(release("v0.2.0-beta", assets: ["BLEProxLock-0.2.0-beta.zip"]), currentVersion: "0.1.0"))
        XCTAssertNil(UpdateCheck.evaluate(release("v0.2.0", prerelease: true), currentVersion: "0.1.0"))
        XCTAssertNil(UpdateCheck.evaluate(release("nightly"), currentVersion: "0.1.0"))
        XCTAssertNil(UpdateCheck.evaluate(release("v0.2.0"), currentVersion: "開発版"))
        XCTAssertNil(UpdateCheck.evaluate(release("v0.2.0"), currentVersion: "0.1.0", skippedVersion: "0.2.0"))
        XCTAssertNotNil(UpdateCheck.evaluate(release("v0.3.0"), currentVersion: "0.1.0", skippedVersion: "0.2.0"))
        XCTAssertNil(UpdateCheck.evaluate(release("v0.2.0", assets: ["BLEProxLock-0.2.0.zip"]), currentVersion: "0.1.0"))
        XCTAssertNil(UpdateCheck.evaluate(release("v0.2.0", assets: ["BLEProxLock-0.1.0.zip", "BLEProxLock-0.1.0.zip.sha256"]), currentVersion: "0.1.0"))
    }

    func test_decodesGitHubJSON() throws {
        let json = """
        {"tag_name":"v1.0.0","body":"## Changes\\r\\n* **fix** `x`","draft":false,"prerelease":false,"assets":[
          {"name":"BLEProxLock-1.0.0.zip","browser_download_url":"https://github.com/a/b.zip","size":10},
          {"name":"BLEProxLock-1.0.0.zip.sha256","browser_download_url":"https://github.com/a/b.sha256"}]}
        """
        let r = try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
        let u = UpdateCheck.evaluate(r, currentVersion: "0.1.0")
        XCTAssertEqual(u?.notes, "Changes\n* fix x")
    }

    func test_notesTruncated() {
        let n = UpdateCheck.plainNotes(String(repeating: "a", count: 50), maxLength: 10)
        XCTAssertEqual(n, "aaaaaaaaaa…")
    }

    func test_parseSHA256() {
        let hex = String(repeating: "ab", count: 32)
        XCTAssertEqual(UpdateCheck.parseSHA256("\(hex)  BLEProxLock-1.0.0.zip\n", expectedName: "BLEProxLock-1.0.0.zip"), hex)
        XCTAssertEqual(UpdateCheck.parseSHA256(hex.uppercased(), expectedName: "x.zip"), hex)
        XCTAssertNil(UpdateCheck.parseSHA256("\(hex)  other.zip", expectedName: "BLEProxLock-1.0.0.zip"))
        XCTAssertNil(UpdateCheck.parseSHA256("zz", expectedName: "x"))
        XCTAssertNil(UpdateCheck.parseSHA256("", expectedName: "x"))
    }

    func test_sha256() throws {
        XCTAssertEqual(UpdateCheck.sha256Hex(of: Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("abc".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try UpdateCheck.sha256Hex(ofFile: url), UpdateCheck.sha256Hex(of: Data("abc".utf8)))
    }

    func test_checkDue() {
        let now = Date()
        XCTAssertTrue(UpdateCheck.isCheckDue(lastCheck: nil, now: now))
        XCTAssertFalse(UpdateCheck.isCheckDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(UpdateCheck.isCheckDue(lastCheck: now.addingTimeInterval(-25 * 3600), now: now))
        XCTAssertTrue(UpdateCheck.isCheckDue(lastCheck: now.addingTimeInterval(3600), now: now))
    }

    func test_settings_autoCheckUpdates_defaultsOnAndRoundTrips() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"schemaVersion":1}"#.utf8))
        XCTAssertTrue(old.autoCheckUpdates)
        var s = AppSettings.initial
        s.autoCheckUpdates = false
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertFalse(back.autoCheckUpdates)
    }
}
