import Foundation
import SystemConfiguration

public protocol RouterMACProviding {
    func currentRouterMAC() -> String?
}

public final class RouterMACProvider: RouterMACProviding {
    private let timeout: TimeInterval

    public init(timeout: TimeInterval = 2) {
        self.timeout = max(0.1, timeout)
    }

    /// Last lookup step for diagnostics (never contains secrets).
    public private(set) var lastDiagnostic = ""

    public func currentRouterMAC() -> String? {
        // macOS resolves the router's hardware address itself and publishes it in the dynamic store.
        // Reading it needs no subprocess and no Local Network permission (arp's table is filtered for apps).
        if let mac = dynamicStoreRouterMAC() { lastDiagnostic = "dynamic store"; return mac }
        guard let routeOutput = run("/sbin/route", arguments: ["-n", "get", "default"], timeout: timeout),
              let gateway = parseDefaultGateway(from: routeOutput) else { lastDiagnostic = "no default gateway"; return nil }
        // Local Network privacy: child processes (arp/ping) only see the LAN once the app itself has
        // used it, and this is what makes macOS ask the user for the permission. The datagram also fills the ARP cache.
        touchLocalNetwork(gateway)
        if let mac = arpMAC(gateway) { return mac }
        let ping = run("/sbin/ping", arguments: ["-c1", "-t1", gateway], timeout: timeout, acceptsNonZeroExit: true)
        let mac = arpMAC(gateway)
        let raw = run("/usr/sbin/arp", arguments: ["-n", gateway], timeout: timeout, acceptsNonZeroExit: true) ?? "nil"
        lastDiagnostic = "gateway \(gateway); ping: \(ping?.split(separator: "\n").last ?? "nil"); arp: \(raw.trimmingCharacters(in: .whitespacesAndNewlines))"
        return mac
    }

    private func dynamicStoreRouterMAC() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "BLEProxLock" as CFString, nil, nil) else { return nil }
        // The primary service first. A VPN (utun) is often primary and has no router hardware
        // address, so fall back to any other service that resolved its router (Wi-Fi, Ethernet).
        var services: [String] = []
        if let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
           let primary = global["PrimaryService"] as? String {
            services.append(primary)
        }
        if let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String] {
            services += keys.compactMap { $0.split(separator: "/").dropFirst(3).first.map(String.init) }
                .filter { !services.contains($0) }.sorted()
        }
        for service in services {
            guard let ipv4 = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(service)/IPv4" as CFString) as? [String: Any]
            else { continue }
            if let mac = routerHardwareAddress(in: ipv4) { return mac }
        }
        return nil
    }

    private func routerHardwareAddress(in ipv4: [String: Any]) -> String? {
        if let mac = ipv4["ARPResolvedHardwareAddress"] as? String, let n = normalizeMAC(mac) { return n }
        if let signature = ipv4["NetworkSignature"] as? String,
           let part = signature.split(separator: ";").first(where: { $0.hasPrefix("IPv4.RouterHardwareAddress=") }) {
            return normalizeMAC(String(part.dropFirst("IPv4.RouterHardwareAddress=".count)))
        }
        return nil
    }

    private func touchLocalNetwork(_ gateway: String) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(9).bigEndian
        guard inet_pton(AF_INET, gateway, &addr.sin_addr) == 1 else { return }
        let byte: UInt8 = 0
        _ = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, [byte], 1, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private func arpMAC(_ gateway: String) -> String? {
        run("/usr/sbin/arp", arguments: ["-n", gateway], timeout: timeout).flatMap(parseRouterMAC)
    }

    private func run(_ executable: String, arguments: [String], timeout: TimeInterval, acceptsNonZeroExit: Bool = false) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let readFinished = DispatchSemaphore(value: 0)
        let dataLock = NSLock()
        var capturedData = Data()
        DispatchQueue.global(qos: .utility).async {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            dataLock.lock()
            capturedData = data
            dataLock.unlock()
            readFinished.signal()
        }

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
            if process.isRunning { process.terminate() }
        }
        process.waitUntilExit()
        guard (acceptsNonZeroExit || process.terminationStatus == 0),
              readFinished.wait(timeout: .now() + 0.5) == .success else { return nil }

        dataLock.lock()
        let data = capturedData
        dataLock.unlock()
        return String(data: data, encoding: .utf8)
    }
}

func parseDefaultGateway(from output: String) -> String? {
    for line in output.split(whereSeparator: \.isNewline) {
        let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts[0].trimmingCharacters(in: .whitespacesAndNewlines) == "gateway" else { continue }
        let gateway = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard isDottedQuadIPv4(gateway) else { return nil }
        return gateway
    }
    return nil
}

private func isDottedQuadIPv4(_ address: String) -> Bool {
    let octets = address.split(separator: ".", omittingEmptySubsequences: false)
    guard octets.count == 4 else { return false }
    return octets.allSatisfy { octet in
        guard !octet.isEmpty,
              octet.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = UInt16(octet) else { return false }
        return value <= 255
    }
}

func parseRouterMAC(from output: String) -> String? {
    for line in output.split(whereSeparator: \.isNewline) {
        guard let marker = line.range(of: " at ") else { continue }
        let remainder = line[marker.upperBound...]
        guard let rawMAC = remainder.split(whereSeparator: \.isWhitespace).first,
              let normalized = normalizeMAC(String(rawMAC)) else { continue }
        return normalized
    }
    return nil
}
