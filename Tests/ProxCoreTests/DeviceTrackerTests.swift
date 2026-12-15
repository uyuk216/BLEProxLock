import XCTest
@testable import ProxCore

final class DeviceTrackerTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

    func test_noSamples_isUnknown() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds())
        XCTAssertEqual(tracker.presence(at: start, strictOffsetDB: 0), .unknown)
    }

    func test_averageAboveLockRSSI_isNear() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds())
        tracker.ingest(rssi: -60, at: start)
        XCTAssertEqual(tracker.presence(at: start, strictOffsetDB: 0), .near)
    }

    func test_belowLockRSSI_forLongerThanDelay_isAway() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds())
        tracker.ingest(rssi: -80, at: start)
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(5.1), strictOffsetDB: 0), .away)
    }

    func test_belowLockRSSI_shorterThanDelay_staysNear() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds())
        tracker.ingest(rssi: -60, at: start)
        XCTAssertEqual(tracker.presence(at: start, strictOffsetDB: 0), .near)
        for second in 1...4 {
            tracker.ingest(rssi: -100, at: start.addingTimeInterval(TimeInterval(second)))
        }
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(5), strictOffsetDB: 0), .near)
    }

    func test_belowLockRSSI_longerThanDelay_becomesAway() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds())
        tracker.ingest(rssi: -60, at: start)
        XCTAssertEqual(tracker.presence(at: start, strictOffsetDB: 0), .near)
        for second in 1...5 {
            tracker.ingest(rssi: -100, at: start.addingTimeInterval(TimeInterval(second)))
        }
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(6.1), strictOffsetDB: 0), .away)
    }

    func test_hysteresis_awayToNear_requiresUnlockRSSI() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds())
        tracker.ingest(rssi: -80, at: start)
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(5.1), strictOffsetDB: 0), .away)
        tracker.ingest(rssi: -60, at: start.addingTimeInterval(6))
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(6), strictOffsetDB: 0), .away)
        for second in 7...11 {
            tracker.ingest(rssi: -45, at: start.addingTimeInterval(TimeInterval(second)))
        }
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(11), strictOffsetDB: 0), .near)
    }

    func test_noSignal_longerThanLostTimeout_isAway() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds())
        tracker.ingest(rssi: -60, at: start)
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(15.1), strictOffsetDB: 0), .away)
    }

    func test_strictOffset_tightensThresholds() {
        let normal = DeviceTracker(thresholds: DeviceThresholds())
        let strict = DeviceTracker(thresholds: DeviceThresholds())
        for second in 0...6 {
            let at = start.addingTimeInterval(TimeInterval(second))
            normal.ingest(rssi: -80, at: at)
            strict.ingest(rssi: -80, at: at)
        }
        XCTAssertEqual(normal.presence(at: start.addingTimeInterval(6), strictOffsetDB: 0), .away)
        XCTAssertEqual(strict.presence(at: start.addingTimeInterval(6), strictOffsetDB: 10), .away)

        for second in 7...11 {
            let at = start.addingTimeInterval(TimeInterval(second))
            normal.ingest(rssi: -40, at: at)
            strict.ingest(rssi: -40, at: at)
        }
        XCTAssertEqual(normal.presence(at: start.addingTimeInterval(11), strictOffsetDB: 0), .near)
        XCTAssertEqual(strict.presence(at: start.addingTimeInterval(11), strictOffsetDB: 10), .away)
    }

    func test_longRunningHistory_keepsPresenceCorrect() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds())
        for second in 0..<10_000 {
            tracker.ingest(rssi: -60, at: start.addingTimeInterval(TimeInterval(second)))
        }
        let latest = start.addingTimeInterval(9_999)
        XCTAssertEqual(tracker.presence(at: latest, strictOffsetDB: 10), .near)

        for second in 10_000...10_004 {
            tracker.ingest(rssi: -100, at: start.addingTimeInterval(TimeInterval(second)))
        }
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(10_010), strictOffsetDB: 10), .away)
    }
}


extension DeviceTrackerTests {
    func test_reset_clearsSamplesPresenceAndThresholdHistory() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds(smoothing: 1))
        tracker.ingest(rssi: -80, at: start)
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(6), strictOffsetDB: 10), .away)
        tracker.reset()
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(100), strictOffsetDB: 0), .unknown)
        tracker.ingest(rssi: -60, at: start.addingTimeInterval(100))
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(100), strictOffsetDB: 0), .near)
        tracker.reset()
        tracker.ingest(rssi: -80, at: start.addingTimeInterval(200))
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(200), strictOffsetDB: 10), .unknown)
    }
}


extension DeviceTrackerTests {
    func test_unknownWhileLocked_becomesNearOnlyAtUnlockRSSI() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds(smoothing: 1))
        tracker.ingest(rssi: -55, at: start)
        XCTAssertEqual(tracker.presence(at: start, strictOffsetDB: 0, screenLocked: true), .unknown)
        tracker.ingest(rssi: -45, at: start.addingTimeInterval(1))
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(1), strictOffsetDB: 0, screenLocked: true), .near)
    }

    func test_unknownWhileLocked_strictOffsetRaisesUnlockThreshold() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds(smoothing: 1))
        tracker.ingest(rssi: -40, at: start)
        XCTAssertEqual(tracker.presence(at: start, strictOffsetDB: 10, screenLocked: true), .unknown)
        tracker.ingest(rssi: -35, at: start.addingTimeInterval(1))
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(1), strictOffsetDB: 10, screenLocked: true), .near)
    }

    func test_unknownWhileUnlocked_becomesNearAtLockRSSI() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds(smoothing: 1))
        tracker.ingest(rssi: -55, at: start)
        XCTAssertEqual(tracker.presence(at: start, strictOffsetDB: 0, screenLocked: false), .near)
    }

    func test_unknownWhileLocked_belowLockRSSI_stillBecomesAwayAfterDelay() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds(smoothing: 1))
        tracker.ingest(rssi: -80, at: start)
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(5.1), strictOffsetDB: 0, screenLocked: true), .away)
    }

    func test_nearWhileLocked_staysNearBetweenThresholds() {
        let tracker = DeviceTracker(thresholds: DeviceThresholds(smoothing: 1))
        tracker.ingest(rssi: -40, at: start)
        XCTAssertEqual(tracker.presence(at: start, strictOffsetDB: 0, screenLocked: true), .near)
        tracker.ingest(rssi: -60, at: start.addingTimeInterval(1))
        XCTAssertEqual(tracker.presence(at: start.addingTimeInterval(1), strictOffsetDB: 0, screenLocked: true), .near)
    }

    // MARK: disconnect grace (field: iPhone link drops ~10 s, IRK removed, lostTimeout 5 s)

    private var fieldThresholds: DeviceThresholds {
        DeviceThresholds(lockRSSI: -80, unlockRSSI: -60, lockDelay: 5, lostTimeout: 5, smoothing: 5)
    }

    func test_strongThenDisconnect_staysNearFor30s_thenAway() {
        let t = DeviceTracker(thresholds: fieldThresholds)
        t.ingest(rssi: -39, at: start)
        XCTAssertEqual(t.presence(at: start, strictOffsetDB: 0), .near)
        XCTAssertEqual(t.noteLinkDown(), 30)
        XCTAssertTrue(t.disconnectGraceActive)
        XCTAssertEqual(t.presence(at: start.addingTimeInterval(10), strictOffsetDB: 0), .near)
        XCTAssertEqual(t.presence(at: start.addingTimeInterval(30), strictOffsetDB: 0), .near)
        XCTAssertEqual(t.presence(at: start.addingTimeInterval(30.5), strictOffsetDB: 0), .away)
    }

    func test_weakThenDisconnect_awayAfterLostTimeout() {
        let t = DeviceTracker(thresholds: DeviceThresholds(lockRSSI: -80, unlockRSSI: -60, lockDelay: 100,
                                                           lostTimeout: 5, smoothing: 5))
        t.ingest(rssi: -60, at: start)
        XCTAssertEqual(t.presence(at: start, strictOffsetDB: 0), .near)
        t.ingest(rssi: -100, at: start.addingTimeInterval(1)) // average -80: at the lock threshold
        XCTAssertNil(t.noteLinkDown())
        XCTAssertFalse(t.disconnectGraceActive)
        XCTAssertEqual(t.presence(at: start.addingTimeInterval(5.5), strictOffsetDB: 0), .near)
        XCTAssertEqual(t.presence(at: start.addingTimeInterval(6.5), strictOffsetDB: 0), .away)
    }

    func test_disconnect_samplesResumeWithinGrace_nearContinues() {
        let t = DeviceTracker(thresholds: fieldThresholds)
        t.ingest(rssi: -40, at: start)
        t.noteLinkDown()
        XCTAssertEqual(t.presence(at: start.addingTimeInterval(10), strictOffsetDB: 0), .near)
        t.ingest(rssi: -42, at: start.addingTimeInterval(10))
        XCTAssertFalse(t.disconnectGraceActive)
        XCTAssertEqual(t.presence(at: start.addingTimeInterval(12), strictOffsetDB: 0), .near)
        // Grace is over: normal lostTimeout applies to later silence.
        XCTAssertEqual(t.presence(at: start.addingTimeInterval(15.5), strictOffsetDB: 0), .away)
    }

    func test_disconnectGrace_weakReadingsStillUseLockDelay() {
        let t = DeviceTracker(thresholds: DeviceThresholds(lockRSSI: -80, unlockRSSI: -60, lockDelay: 5,
                                                           lostTimeout: 5, smoothing: 1))
        t.ingest(rssi: -40, at: start)
        t.noteLinkDown()
        t.ingest(rssi: -95, at: start.addingTimeInterval(2)) // weak advertisement while reconnecting
        XCTAssertEqual(t.presence(at: start.addingTimeInterval(7.5), strictOffsetDB: 0), .away)
    }

    func test_disconnectGrace_neverShortensLongLostTimeout() {
        let t = DeviceTracker(thresholds: DeviceThresholds(lostTimeout: 60))
        t.ingest(rssi: -40, at: start)
        XCTAssertEqual(t.noteLinkDown(), 60)
    }

    func test_reset_clearsDisconnectGrace() {
        let t = DeviceTracker(thresholds: fieldThresholds)
        t.ingest(rssi: -40, at: start)
        t.noteLinkDown()
        t.reset()
        XCTAssertFalse(t.disconnectGraceActive)
    }
}
