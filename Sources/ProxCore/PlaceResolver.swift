import Foundation

public func normalizeMAC(_ raw: String) -> String? {
    let groups = raw.split(separator: ":", omittingEmptySubsequences: false)
    guard groups.count == 6 else { return nil }

    var normalized: [String] = []
    normalized.reserveCapacity(6)
    for group in groups {
        guard (1...2).contains(group.count),
              group.unicodeScalars.allSatisfy({ scalar in
                  (48...57).contains(scalar.value) || (65...70).contains(scalar.value) || (97...102).contains(scalar.value)
              }),
              let byte = UInt8(group, radix: 16) else { return nil }
        normalized.append(String(format: "%02x", byte))
    }
    return normalized.joined(separator: ":")
}

public func resolveMode(routerMAC: String?, places: [PlaceProfile], defaultMode: PlaceMode) -> PlaceMode {
    guard let routerMAC = routerMAC.flatMap(normalizeMAC) else { return defaultMode }
    for place in places {
        if place.routerMACs.contains(where: { normalizeMAC($0) == routerMAC }) {
            return place.mode
        }
    }
    return defaultMode
}
