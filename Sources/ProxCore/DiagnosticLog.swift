import Foundation

/// Opt-in diagnostic log: owner-only (0600), capped at `maxBytes` with one rotation (`.1`).
/// Callers must pass redacted text (see `redactNetwork` / `shortHash`); never secrets.
public final class DiagnosticLog {
    public static let defaultMaxBytes = 1_000_000

    private let url: URL
    private let maxBytes: Int
    private let lock = NSLock()

    public init(url: URL, maxBytes: Int = DiagnosticLog.defaultMaxBytes) {
        self.url = url
        self.maxBytes = max(1, maxBytes)
    }

    public var rotatedURL: URL { url.appendingPathExtension("1") }

    public func append(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        let data = Data(line.utf8)
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int,
           size + data.count > maxBytes {
            try? fm.removeItem(at: rotatedURL)
            try? fm.moveItem(at: url, to: rotatedURL)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rotatedURL.path)
        }
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return }
        } else {
            // Files written by older versions were 0644.
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        handle.write(data)
    }

    /// Short, stable, non-reversible tag for an identifier (device name/id, MAC, IP), e.g. "#3fa9c1".
    public static func shortHash(_ value: String) -> String {
        var hash: UInt32 = 2_166_136_261 // FNV-1a
        for byte in value.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return "#" + String(format: "%06x", hash & 0xFF_FFFF)
    }

    private static let macPattern = try! NSRegularExpression(
        pattern: #"\b[0-9A-Fa-f]{1,2}(?::[0-9A-Fa-f]{1,2}){5}\b"#)
    private static let ipv4Pattern = try! NSRegularExpression(
        pattern: #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#)

    /// Replaces MAC and IPv4 addresses with short hashes.
    public static func redactNetwork(_ text: String) -> String {
        var out = text
        for pattern in [macPattern, ipv4Pattern] {
            let ns = out as NSString
            let matches = pattern.matches(in: out, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let found = ns.substring(with: match.range)
                out = (out as NSString).replacingCharacters(in: match.range, with: shortHash(found.lowercased()))
            }
        }
        return out
    }
}
