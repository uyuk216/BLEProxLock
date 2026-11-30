import XCTest
@testable import ProxCore

final class RuleEngineTests: XCTestCase {
    private struct LockCase {
        let devices: [DeviceSnapshot]
        let placeMode: PlaceMode
        let isLocked: Bool
        let expected: Decision
    }

    func test_requiredAway_locks_evenIfGroupNear() {
        let cases = [
            LockCase(
                devices: [
                    DeviceSnapshot(id: "phone", role: .required, presence: .away),
                    DeviceSnapshot(id: "watch", role: .group, presence: .near)
                ], placeMode: .normal, isLocked: false, expected: .lock
            )
        ]
        assertCases(cases)
    }

    func test_allGroupAway_locks() {
        let cases = [
            LockCase(
                devices: [
                    DeviceSnapshot(id: "watch", role: .group, presence: .away),
                    DeviceSnapshot(id: "tablet", role: .group, presence: .away)
                ], placeMode: .normal, isLocked: false, expected: .lock
            )
        ]
        assertCases(cases)
    }

    func test_anyGroupNear_keepsUnlocked() {
        let cases = [
            LockCase(
                devices: [
                    DeviceSnapshot(id: "watch", role: .group, presence: .near),
                    DeviceSnapshot(id: "tablet", role: .group, presence: .away)
                ], placeMode: .normal, isLocked: false, expected: .none
            )
        ]
        assertCases(cases)
    }

    func test_suspendedPlace_neverLocks() {
        let cases = [
            LockCase(
                devices: [DeviceSnapshot(id: "phone", role: .required, presence: .away)],
                placeMode: .suspended, isLocked: false, expected: .none
            ),
            LockCase(
                devices: [DeviceSnapshot(id: "phone", role: .required, presence: .near)],
                placeMode: .suspended, isLocked: true, expected: .none
            )
        ]
        assertCases(cases)
    }

    func test_unlock_needsAllRequiredNear_andAnyGroupNear() {
        let cases = [
            LockCase(
                devices: [DeviceSnapshot(id: "phone", role: .required, presence: .near)],
                placeMode: .normal, isLocked: true, expected: .unlock
            ),
            LockCase(
                devices: [DeviceSnapshot(id: "phone", role: .required, presence: .away)],
                placeMode: .normal, isLocked: true, expected: .none
            ),
            LockCase(
                devices: [
                    DeviceSnapshot(id: "phone", role: .required, presence: .near),
                    DeviceSnapshot(id: "watch", role: .group, presence: .near)
                ], placeMode: .normal, isLocked: true, expected: .unlock
            ),
            LockCase(
                devices: [
                    DeviceSnapshot(id: "phone", role: .required, presence: .near),
                    DeviceSnapshot(id: "tablet", role: .required, presence: .near),
                    DeviceSnapshot(id: "watch", role: .group, presence: .away)
                ], placeMode: .normal, isLocked: true, expected: .none
            ),
            LockCase(
                devices: [
                    DeviceSnapshot(id: "phone", role: .required, presence: .away),
                    DeviceSnapshot(id: "watch", role: .group, presence: .near)
                ], placeMode: .normal, isLocked: true, expected: .none
            )
        ]
        assertCases(cases)
    }

    func test_noDevices_orAllIgnored_returnsNone() {
        let cases = [
            LockCase(devices: [], placeMode: .normal, isLocked: false, expected: .none),
            LockCase(
                devices: [DeviceSnapshot(id: "watch", role: .ignored, presence: .away)],
                placeMode: .normal, isLocked: false, expected: .none
            ),
            LockCase(
                devices: [DeviceSnapshot(id: "watch", role: .ignored, presence: .near)],
                placeMode: .normal, isLocked: true, expected: .none
            )
        ]
        assertCases(cases)
    }

    func test_unknownPresence_neverLocks() {
        let cases = [
            LockCase(
                devices: [DeviceSnapshot(id: "phone", role: .required, presence: .unknown)],
                placeMode: .normal, isLocked: false, expected: .none
            ),
            LockCase(
                devices: [
                    DeviceSnapshot(id: "watch", role: .group, presence: .away),
                    DeviceSnapshot(id: "tablet", role: .group, presence: .unknown)
                ], placeMode: .normal, isLocked: false, expected: .none
            )
        ]
        assertCases(cases)
    }

    private func assertCases(_ cases: [LockCase], file: StaticString = #filePath, line: UInt = #line) {
        for (index, testCase) in cases.enumerated() {
            XCTAssertEqual(
                decide(devices: testCase.devices, placeMode: testCase.placeMode, isLocked: testCase.isLocked),
                testCase.expected,
                "case \(index)",
                file: file,
                line: line
            )
        }
    }
}


extension RuleEngineTests {
    func test_unknownRequired_blocksGroupOnlyLockDuringGrace() {
        XCTAssertEqual(decide(devices: [
            DeviceSnapshot(id: "phone", role: .required, presence: .unknown),
            DeviceSnapshot(id: "watch", role: .group, presence: .away)
        ], placeMode: .normal, isLocked: false), .none)
    }
}
