import Foundation
import CryptoKit

/// Pure, testable parts of the in-app updater (network/UI live in ProxLockApp/Updater.swift).

/// A release version "X.Y.Z". Prerelease / build suffixes and anything else are rejected.
public struct ReleaseVersion: Comparable, Equatable, CustomStringConvertible {
    public let major: Int, minor: Int, patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major; self.minor = minor; self.patch = patch
    }

    /// Accepts "1.2.3" or "v1.2.3" (tags). Returns nil for "1.2", "1.2.3-beta", "v1.2.3+4", garbage.
    public init?(_ raw: String) {
        var s = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var nums: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 9, p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(p) else { return nil }
            nums.append(n)
        }
        major = nums[0]; minor = nums[1]; patch = nums[2]
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (a: ReleaseVersion, b: ReleaseVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }
}

/// Subset of the GitHub "latest release" JSON.
public struct GitHubRelease: Decodable, Equatable {
    public struct Asset: Decodable, Equatable {
        public let name: String
        public let browserDownloadURL: URL
        public let size: Int?
        enum CodingKeys: String, CodingKey { case name, size; case browserDownloadURL = "browser_download_url" }
        public init(name: String, browserDownloadURL: URL, size: Int? = nil) {
            self.name = name; self.browserDownloadURL = browserDownloadURL; self.size = size
        }
    }
    public let tagName: String
    public let body: String?
    public let draft: Bool?
    public let prerelease: Bool?
    public let assets: [Asset]
    enum CodingKeys: String, CodingKey { case tagName = "tag_name", body, draft, prerelease, assets }
    public init(tagName: String, body: String?, draft: Bool? = false, prerelease: Bool? = false, assets: [Asset]) {
        self.tagName = tagName; self.body = body; self.draft = draft; self.prerelease = prerelease; self.assets = assets
    }
}

/// An update that is newer than the running version and has both required assets.
public struct AvailableUpdate: Equatable {
    public let version: ReleaseVersion
    public let notes: String
    public let zipURL: URL
    public let shaURL: URL
}

public enum UpdateCheck {
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/uyuk216/BLEProxLock/releases/latest")!
    public static let zipPrefix = "BLEProxLock-"

    /// Returns the update to offer, or nil (not newer, skipped, prerelease/draft, bad tag, missing assets).
    public static func evaluate(_ release: GitHubRelease, currentVersion: String, skippedVersion: String? = nil,
                                maxNotesLength: Int = 1500) -> AvailableUpdate? {
        guard release.draft != true, release.prerelease != true,
              let remote = ReleaseVersion(release.tagName),
              let current = ReleaseVersion(currentVersion), remote > current else { return nil }
        if let skipped = skippedVersion.flatMap(ReleaseVersion.init), skipped == remote { return nil }
        let zipName = "\(zipPrefix)\(remote).zip"
        guard let zip = release.assets.first(where: { $0.name == zipName }),
              let sha = release.assets.first(where: { $0.name == zipName + ".sha256" }),
              zip.browserDownloadURL.scheme == "https", sha.browserDownloadURL.scheme == "https" else { return nil }
        return AvailableUpdate(version: remote, notes: plainNotes(release.body ?? "", maxLength: maxNotesLength),
                               zipURL: zip.browserDownloadURL, shaURL: sha.browserDownloadURL)
    }

    /// Release notes as plain text: CR removed, Markdown heading/emphasis markers dropped, truncated.
    public static func plainNotes(_ body: String, maxLength: Int) -> String {
        var lines: [String] = []
        for raw in body.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n") {
            var line = raw
            while line.hasPrefix("#") { line.removeFirst() }
            line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            lines.append(line.trimmingCharacters(in: .whitespaces))
        }
        var text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        if text.count > maxLength { text = String(text.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines) + "…" }
        return text
    }

    /// Reads the hex digest from a `shasum -a 256` line ("<hex>  <name>"). The file name, if present, must match.
    public static func parseSHA256(_ text: String, expectedName: String) -> String? {
        let fields = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" })
        guard let hex = fields.first?.lowercased(), hex.count == 64,
              hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        if fields.count >= 2 {
            let name = fields[1].hasPrefix("*") ? String(fields[1].dropFirst()) : String(fields[1])
            guard name == expectedName else { return nil }
        }
        return hex
    }

    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Streams a file through SHA-256 (release zips can be several MB).
    public static func sha256Hex(ofFile url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Whether an automatic check is due.
    public static func isCheckDue(lastCheck: Date?, now: Date, interval: TimeInterval = 24 * 3600) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval || now < lastCheck
    }
}
