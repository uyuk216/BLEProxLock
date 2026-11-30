import XCTest
@testable import ProxCore

final class PlaceResolverTests: XCTestCase {
    func test_normalizeMAC_padsAndLowercases() {
        XCTAssertEqual(normalizeMAC("AA:BB:CC:DD:EE:F"), "aa:bb:cc:dd:ee:0f")
    }

    func test_normalizeMAC_rejectsGarbage() {
        for value in ["", "(incomplete)", "aa:bb:cc:dd:ee", "aa:bb:cc:dd:ee:ff:00", "gg:bb:cc:dd:ee:ff", "aa::cc:dd:ee:ff", "aabb:cc:dd:ee:ff", "Ａa:bb:cc:dd:ee:ff", "aa:bb:cc:dd:ee:😀"] {
            XCTAssertNil(normalizeMAC(value), "Expected \(value) to be rejected")
        }
    }

    func test_homeMAC_returnsSuspended() {
        let places = [PlaceProfile(name: "家", routerMACs: ["AA:BB:CC:DD:EE:FF"], mode: .suspended)]
        XCTAssertEqual(resolveMode(routerMAC: "aa:bb:cc:dd:ee:ff", places: places, defaultMode: .normal), .suspended)
    }

    func test_unknownOrNilMAC_returnsDefaultMode() {
        let places = [PlaceProfile(name: "家", routerMACs: ["aa:bb:cc:dd:ee:ff"], mode: .suspended)]
        XCTAssertEqual(resolveMode(routerMAC: nil, places: places, defaultMode: .strict), .strict)
        XCTAssertEqual(resolveMode(routerMAC: "00:11:22:33:44:55", places: places, defaultMode: .normal), .normal)
    }

    func test_resolveMode_matchesAnyMACInProfile() {
        let places = [PlaceProfile(name: "Office", routerMACs: ["aa:bb:cc:dd:ee:ff", "12:34:56:78:9a:bc"], mode: .strict)]
        XCTAssertEqual(resolveMode(routerMAC: "12:34:56:78:9A:BC", places: places, defaultMode: .normal), .strict)
    }

    func test_parseDefaultGateway_readsRouteOutput() {
        let output = "route to: default\ndestination: default\n       gateway: 192.168.1.1\n     interface: en0\n"
        XCTAssertEqual(parseDefaultGateway(from: output), "192.168.1.1")
        XCTAssertNil(parseDefaultGateway(from: "route to: default\n interface: en0\n"))
    }

    func test_parseDefaultGateway_rejectsInvalidIPv4() {
        for gateway in ["-n", "fe80::1%en0", "999.1.1.1"] {
            XCTAssertNil(parseDefaultGateway(from: "gateway: \(gateway)\n"), "Expected \(gateway) to be rejected")
        }
    }

    func test_parseRouterMAC_readsARPOutputAndRejectsIncomplete() {
        XCTAssertEqual(parseRouterMAC(from: "? (192.168.1.1) at AA:BB:CC:DD:EE:FF on en0 ifscope [ethernet]"), "aa:bb:cc:dd:ee:ff")
        XCTAssertNil(parseRouterMAC(from: "? (192.168.1.1) at (incomplete) on en0 ifscope [ethernet]"))
        XCTAssertNil(parseRouterMAC(from: "no matching ARP entry"))
    }
}
