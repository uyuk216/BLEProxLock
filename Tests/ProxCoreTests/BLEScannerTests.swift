import XCTest
@testable import ProxCore

final class BLEScannerTests: XCTestCase {
    func testRemovalWithoutActiveTokenRequestsCancelOnlyOnce() {
        var attempt = ConnectionAttempt()
        let removal = ConnectionAttempt.EndEvent.cancel(token: nil)
        XCTAssertTrue(removal.requestsCancellation)
        XCTAssertEqual(attempt.end(removal), .ended)
        let fence = attempt.cancellationToken!
        XCTAssertNil(attempt.token)
        XCTAssertNil(attempt.begin())
        XCTAssertEqual(attempt.end(removal), .ignored)
        XCTAssertEqual(attempt.cancellationToken, fence)
        // A missing callback still releases the orphan's fence and permits re-add.
        XCTAssertEqual(attempt.releaseCancellation(token: fence), .cancellationAcknowledged)
        let next = attempt.begin()!
        XCTAssertEqual(attempt.end(removal), .ignored)
        XCTAssertEqual(attempt.token, next)
        XCTAssertEqual(attempt.releaseCancellation(token: fence), .ignored)
        XCTAssertEqual(attempt.end(.callback), .ignored)
        XCTAssertEqual(attempt.token, next)
        XCTAssertEqual(attempt.end(.callback), .ended)
    }

    func testRemovalWithoutActiveTokenPreservesLateAcknowledgement() {
        var attempt = ConnectionAttempt()
        let old = attempt.begin()!
        XCTAssertEqual(attempt.end(.cancel(token: old)), .ended)
        XCTAssertEqual(attempt.releaseCancellation(token: old), .cancellationAcknowledged)
        XCTAssertNil(attempt.token)

        let removal = ConnectionAttempt.EndEvent.cancel(token: nil)
        XCTAssertEqual(attempt.end(removal), .ended)
        let fence = attempt.cancellationToken!
        XCTAssertNotEqual(fence, old)
        XCTAssertEqual(attempt.end(removal), .ignored)
        // The old real callback still owns its slot; removal did not consume it.
        XCTAssertEqual(attempt.end(.callback), .ignored)
        XCTAssertEqual(attempt.cancellationToken, fence)
        XCTAssertNil(attempt.begin())
        XCTAssertEqual(attempt.end(.callback), .cancellationAcknowledged)
        XCTAssertEqual(attempt.end(.callback), .ignored)
        XCTAssertEqual(attempt.releaseCancellation(token: fence), .ignored)
        XCTAssertNotNil(attempt.begin())
    }

    func testRemovalWithActiveTokenPreservesAttemptFence() {
        var attempt = ConnectionAttempt()
        let token = attempt.begin()!
        let removal = ConnectionAttempt.EndEvent.cancel(token: token)
        XCTAssertTrue(removal.requestsCancellation)
        XCTAssertEqual(attempt.end(removal), .ended)
        XCTAssertNil(attempt.token)
        XCTAssertEqual(attempt.cancellationToken, token)
        XCTAssertNil(attempt.begin())
        XCTAssertEqual(attempt.end(removal), .ignored)
        XCTAssertEqual(attempt.end(.callback), .cancellationAcknowledged)
        let next = attempt.begin()!
        XCTAssertEqual(attempt.end(removal), .ignored)
        XCTAssertEqual(attempt.releaseCancellation(token: token), .ignored)
        XCTAssertEqual(attempt.token, next)
        XCTAssertEqual(attempt.end(.callback), .ended)
    }

    func testRealCallbackAfterRemovalAcknowledgesOnlyOnce() {
        for hasActiveToken in [false, true] {
            var attempt = ConnectionAttempt()
            let token = hasActiveToken ? attempt.begin() : nil
            XCTAssertEqual(attempt.end(.cancel(token: token)), .ended)
            let fence = attempt.cancellationToken!
            XCTAssertFalse(ConnectionAttempt.EndEvent.callback.requestsCancellation)
            XCTAssertEqual(attempt.end(.callback), .cancellationAcknowledged)
            XCTAssertNil(attempt.cancellationToken)
            XCTAssertEqual(attempt.end(.callback), .ignored)
            XCTAssertEqual(attempt.releaseCancellation(token: fence), .ignored)
            XCTAssertNotNil(attempt.begin())
        }
    }

    func testTerminalCallbacksEndAttemptOnlyOnce() {
        var attempt = ConnectionAttempt()
        XCTAssertNotNil(attempt.begin())
        XCTAssertEqual(attempt.end(.callback), .ended)
        XCTAssertEqual(attempt.end(.callback), .ignored)
        XCTAssertEqual(attempt.end(.callback), .ignored)
    }

    func testWatchdogFencesRetryUntilLateTerminalCallback() {
        var attempt = ConnectionAttempt()
        let token = attempt.begin()!
        XCTAssertEqual(attempt.end(.cancel(token: token)), .ended)
        XCTAssertTrue(attempt.awaitingCancellation)
        // Even if backoff has elapsed, a new attempt cannot begin yet.
        XCTAssertNil(attempt.begin())
        XCTAssertEqual(attempt.end(.cancel(token: token)), .ignored)
        XCTAssertEqual(attempt.end(.callback), .cancellationAcknowledged)
        XCTAssertFalse(attempt.awaitingCancellation)
        XCTAssertEqual(attempt.end(.callback), .ignored)
        let next = attempt.begin()!
        XCTAssertNotEqual(next, token)
        // Obsolete watchdog work must not end the newer attempt.
        XCTAssertEqual(attempt.end(.cancel(token: token)), .ignored)
        XCTAssertEqual(attempt.token, next)
        XCTAssertEqual(attempt.end(.callback), .ended)
    }

    func testFenceTimeoutReleasesNextAttemptAndRejectsOldTimers() {
        var attempt = ConnectionAttempt()
        let old = attempt.begin()!
        XCTAssertEqual(attempt.end(.cancel(token: old)), .ended)
        XCTAssertEqual(attempt.cancellationToken, old)
        XCTAssertNil(attempt.begin())
        XCTAssertEqual(attempt.releaseCancellation(token: UUID()), .ignored)
        XCTAssertTrue(attempt.awaitingCancellation)
        XCTAssertEqual(attempt.releaseCancellation(token: old), .cancellationAcknowledged)
        XCTAssertNil(attempt.cancellationToken)
        let next = attempt.begin()!
        XCTAssertNotEqual(next, old)
        XCTAssertEqual(attempt.releaseCancellation(token: old), .ignored)
        XCTAssertEqual(attempt.token, next)
    }

    func testLateCallbackAfterTimeoutDoesNotEndNewAttempt() {
        var attempt = ConnectionAttempt()
        let old = attempt.begin()!
        XCTAssertEqual(attempt.end(.cancel(token: old)), .ended)
        XCTAssertEqual(attempt.releaseCancellation(token: old), .cancellationAcknowledged)
        let next = attempt.begin()!
        XCTAssertEqual(attempt.end(.callback), .ignored)
        XCTAssertEqual(attempt.token, next)
        XCTAssertEqual(attempt.end(.callback), .ended)
    }

    func testRealAcknowledgementInvalidatesFallbackBeforeTimeout() {
        var attempt = ConnectionAttempt()
        let old = attempt.begin()!
        XCTAssertEqual(attempt.end(.cancel(token: old)), .ended)
        XCTAssertEqual(attempt.end(.callback), .cancellationAcknowledged)
        // Scanner cancels the work item on this outcome; even already queued
        // fallback work is harmless because its token is no longer pending.
        XCTAssertNil(attempt.cancellationToken)
        XCTAssertEqual(attempt.releaseCancellation(token: old), .ignored)
        let next = attempt.begin()!
        XCTAssertEqual(attempt.releaseCancellation(token: old), .ignored)
        XCTAssertEqual(attempt.token, next)
        XCTAssertEqual(attempt.end(.callback), .ended)
    }

    func testLateAcknowledgementCannotReleaseNewerFence() {
        var attempt = ConnectionAttempt()
        let old = attempt.begin()!
        XCTAssertEqual(attempt.end(.cancel(token: old)), .ended)
        XCTAssertEqual(attempt.releaseCancellation(token: old), .cancellationAcknowledged)
        let next = attempt.begin()!
        XCTAssertEqual(attempt.end(.cancel(token: next)), .ended)
        XCTAssertEqual(attempt.end(.callback), .ignored)
        XCTAssertEqual(attempt.cancellationToken, next)
        XCTAssertEqual(attempt.releaseCancellation(token: old), .ignored)
        XCTAssertEqual(attempt.end(.callback), .cancellationAcknowledged)
        XCTAssertEqual(attempt.releaseCancellation(token: next), .ignored)
        XCTAssertNotNil(attempt.begin())
    }

    func testMissingOldAcknowledgementStillAllowsTokenedRecovery() {
        var attempt = ConnectionAttempt()
        let old = attempt.begin()!
        XCTAssertEqual(attempt.end(.cancel(token: old)), .ended)
        XCTAssertEqual(attempt.releaseCancellation(token: old), .cancellationAcknowledged)
        let next = attempt.begin()!
        // Tokenless events are ambiguous after a timeout. The connect watchdog
        // or connected-state polling can still reconcile this exact attempt.
        XCTAssertEqual(attempt.end(.callback), .ignored)
        XCTAssertEqual(attempt.token, next)
        XCTAssertEqual(attempt.end(.disconnected(token: next)), .ended)
        XCTAssertNotNil(attempt.begin())
    }

    func testOldWatchdogAfterOrdinaryFailureCannotEndRetry() {
        var attempt = ConnectionAttempt()
        let old = attempt.begin()!
        XCTAssertEqual(attempt.end(.callback), .ended)
        let next = attempt.begin()!
        XCTAssertEqual(attempt.end(.cancel(token: old)), .ignored)
        XCTAssertEqual(attempt.token, next)
        XCTAssertEqual(attempt.end(.disconnected(token: next)), .ended)
    }

    func testConnectWatchdogDuration() {
        XCTAssertEqual(BLEScannerTiming.connectWatchdog, 30)
        XCTAssertEqual(BLEScannerTiming.cancellationFenceRelease, 5)
    }

    func testRSSIBoundaries() {
        XCTAssertFalse(isValidRSSI(-128))
        XCTAssertTrue(isValidRSSI(-127))
        XCTAssertTrue(isValidRSSI(-1))
        XCTAssertFalse(isValidRSSI(0))
        XCTAssertFalse(isValidRSSI(127))
        XCTAssertFalse(isValidRSSI(Int.min))
        XCTAssertFalse(isValidRSSI(Int.max))
    }

    func testBackoffSequenceAndCap() {
        var backoff = ReconnectBackoff()
        XCTAssertEqual((0..<10).map { _ in backoff.nextDelay() },
                       [1, 2, 4, 8, 16, 30, 30, 30, 30, 30])
    }

    func testBackoffReset() {
        var backoff = ReconnectBackoff()
        for _ in 0..<10 { _ = backoff.nextDelay() }
        backoff.reset()
        XCTAssertEqual(backoff.nextDelay(), 1)
        XCTAssertEqual(backoff.nextDelay(), 2)
        backoff.reset()
        backoff.reset()
        XCTAssertEqual(backoff.nextDelay(), 1)
    }

    // MARK: - Link drops (field data 2026-12-15)

    func testReconnectIsImmediateAfterHealthyConnectionDrop() {
        var policy = ReconnectPolicy()
        policy.noteConnected()
        policy.notePeerDisconnect(connectedFor: 90)
        XCTAssertEqual(policy.nextDelay(), 0)
        XCTAssertEqual(policy.nextDelay(), 0)
        XCTAssertEqual(policy.nextDelay(), 0)
        // Repeated failures after that fall back to the exponential backoff.
        XCTAssertEqual((0..<4).map { _ in policy.nextDelay() }, [1, 2, 4, 8])
    }

    func testReconnectKeepsBackoffForConnectFailuresAndShortLinks() {
        var policy = ReconnectPolicy()
        XCTAssertEqual((0..<3).map { _ in policy.nextDelay() }, [1, 2, 4])
        policy.noteConnected()
        policy.notePeerDisconnect(connectedFor: 1)   // dropped right after connecting
        XCTAssertEqual(policy.nextDelay(), 1)
        XCTAssertEqual(policy.nextDelay(), 2)
        // A later healthy link restores immediate reconnects.
        policy.noteConnected()
        policy.notePeerDisconnect(connectedFor: ReconnectPolicy.healthyDuration)
        XCTAssertEqual(policy.nextDelay(), 0)
    }

    func testConnectModeUsesAdvertisementsOnlyWhileDisconnected() {
        XCTAssertTrue(SampleRouting.accepts(tracking: .connect, source: .advertisement, connected: false))
        XCTAssertFalse(SampleRouting.accepts(tracking: .connect, source: .connection, connected: false))
        // Connected: only the GATT RSSI reads, never both (no double samples).
        XCTAssertTrue(SampleRouting.accepts(tracking: .connect, source: .connection, connected: true))
        XCTAssertFalse(SampleRouting.accepts(tracking: .connect, source: .advertisement, connected: true))
    }

    func testAdvertiseModeIgnoresConnectionState() {
        for connected in [false, true] {
            XCTAssertTrue(SampleRouting.accepts(tracking: .advertise, source: .advertisement, connected: connected))
            XCTAssertFalse(SampleRouting.accepts(tracking: .advertise, source: .connection, connected: connected))
        }
    }
}
