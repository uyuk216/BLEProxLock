import XCTest
@testable import ProxCore

final class CoordinatorTests: XCTestCase {
    private final class FakeSignalSource: SignalSource {
        var isAvailable = true
        var onSample: ((String, Int, Date) -> Void)?
        var onLinkChange: ((String, Bool, Date) -> Void)?
    }

    private final class FakeScreen: ScreenControlling {
        var isLocked = false
        var lockCalls = 0
        var unlockCalls = 0
        var failLock = false
        var failUnlock = false
        var updatesLockState = true
        var receivedStoredPassword = false
        var unlockOutcome: UnlockOutcome = .submitted
        enum Failure: Error { case operation }

        func lock() throws {
            lockCalls += 1
            if failLock { throw Failure.operation }
            if updatesLockState { isLocked = true }
        }

        func unlock(password: String) throws -> UnlockOutcome {
            unlockCalls += 1
            receivedStoredPassword = password == "test-only-password"
            if failUnlock { throw Failure.operation }
            if updatesLockState && unlockOutcome == .submitted { isLocked = false }
            return unlockOutcome
        }
    }

    private final class FakeRouter: RouterMACProviding {
        var mac: String?
        var calls = 0
        func currentRouterMAC() -> String? {
            calls += 1
            return mac
        }
    }

    private final class FakePasswords: PasswordStore {
        var value: String? = "test-only-password"
        var reads = 0
        var inaccessible = false
        func load() -> PasswordLoad {
            reads += 1
            if inaccessible { return .inaccessible }
            return value.map { .found($0) } ?? .notFound
        }
        var isRegistered: Bool { value != nil }
        func write(_ p: String) throws { value = p }
        func clear() throws { value = nil }
    }

    private final class Fixture {
        var now = Date(timeIntervalSince1970: 1_000)
        let source = FakeSignalSource()
        let screen = FakeScreen()
        let router = FakeRouter()
        let passwords = FakePasswords()
        var settings = AppSettings(
            devices: [device("phone")],
            places: [PlaceProfile(name: "Home", routerMACs: ["aa:bb:cc:dd:ee:ff"], mode: .suspended)],
            defaultMode: .normal,
            strictOffsetDB: 10
        )

        static func device(_ id: String, role: Role = .required) -> DeviceConfig {
            DeviceConfig(id: id, name: id, role: role, tracking: .connect,
                         thresholds: DeviceThresholds(lockDelay: 5, lostTimeout: 120, smoothing: 1))
        }

        func makeCoordinator() -> Coordinator {
            let c = Coordinator(settings: settings, source: source, screen: screen,
                                router: router, passwords: passwords, clock: { [unowned self] in self.now })
            // These tests jump the clock between ticks; sleep-gap handling has its own tests.
            c.sleepGapThreshold = .greatestFiniteMagnitude
            return c
        }

        func sample(_ rssi: Int, id: String = "phone") {
            source.onSample?(id, rssi, now)
        }

        func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }

        /// Required device goes away, the Coordinator locks, and the next tick observes the
        /// lock, which starts a Coordinator-caused (auto-unlock eligible) episode.
        func lockViaCoordinator(_ c: Coordinator) {
            sample(-80); advance(6); c.tick()
            precondition(screen.isLocked)
            c.tick()
        }
    }

    func test_tick_locksWhenRequiredDeviceAway() {
        let f = Fixture(); let coordinator = f.makeCoordinator()
        f.sample(-80); f.advance(6)
        coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
        XCTAssertNil(coordinator.warning)
    }

    func test_tick_doesNothing_whenSourceUnavailable() {
        for locked in [false, true] {
            let f = Fixture(); f.screen.isLocked = locked
            let coordinator = f.makeCoordinator()
            f.sample(locked ? -30 : -80); f.advance(6)
            f.source.isAvailable = false
            coordinator.tick()
            XCTAssertEqual(f.screen.lockCalls, 0)
            XCTAssertEqual(f.screen.unlockCalls, 0)
            XCTAssertEqual(f.router.calls, 0)
            XCTAssertEqual(f.passwords.reads, 0)
            XCTAssertEqual(coordinator.warning, .bluetoothUnavailable)
        }
    }

    func test_tick_doesNothing_duringSuppressWindow() {
        for locked in [false, true] {
            let f = Fixture()
            let coordinator = f.makeCoordinator()
            if locked { f.lockViaCoordinator(coordinator) }
            let lockCallsBefore = f.screen.lockCalls
            f.sample(locked ? -30 : -80); f.advance(6)
            coordinator.suppressAutoLock(until: f.now.addingTimeInterval(60))
            coordinator.tick()
            XCTAssertEqual(f.screen.lockCalls, lockCallsBefore)
            XCTAssertEqual(f.screen.unlockCalls, 0)
            XCTAssertEqual(f.router.calls, 0)
            f.advance(60)
            coordinator.tick()
            XCTAssertEqual(f.screen.lockCalls - lockCallsBefore + f.screen.unlockCalls, 1)
        }
    }

    func test_status_reportsRSSIPresenceAndPlace() {
        let f = Fixture(); f.router.mac = "AA:BB:CC:DD:EE:FF"
        let coordinator = f.makeCoordinator()
        coordinator.refreshRouterMAC()
        f.sample(-50)
        let status = coordinator.status()
        XCTAssertEqual(status.devices.first?.rssi, -50)
        XCTAssertEqual(status.devices.first?.presence, .near)
        XCTAssertEqual(status.placeMode, .suspended)
        XCTAssertEqual(status.routerMAC, "AA:BB:CC:DD:EE:FF")
    }

    func test_ignoredOverride_preventsLockAndShowsIgnoredRole() {
        let f = Fixture()
        let coordinator = f.makeCoordinator()
        coordinator.ignoredDeviceIDs = ["phone"]
        f.sample(-90); f.advance(6)
        coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 0)
        XCTAssertEqual(coordinator.status().devices.first?.role, .ignored)
    }

    func test_tick_suspendedAtHome_neverLocks() {
        let f = Fixture(); f.router.mac = "AA:BB:CC:DD:EE:FF"
        let coordinator = f.makeCoordinator()
        coordinator.refreshRouterMAC()
        f.sample(-80); f.advance(6)
        coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 0)
        f.screen.isLocked = true
        f.sample(-30)
        coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 0)
    }

    func test_tick_unlocksWithStoredPassword() {
        let f = Fixture()
        let coordinator = f.makeCoordinator()
        f.lockViaCoordinator(coordinator)
        f.sample(-30)
        coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
        XCTAssertTrue(f.screen.receivedStoredPassword)
        XCTAssertNil(coordinator.warning)
    }

    func test_tick_noPassword_doesNotUnlock() {
        let f = Fixture(); f.passwords.value = nil
        let coordinator = f.makeCoordinator()
        f.lockViaCoordinator(coordinator)
        f.sample(-30)
        coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 0)
        XCTAssertNil(coordinator.warning)
    }

    func test_lockFailure_isReported_andNotRetriedInTightLoop() {
        let f = Fixture(); f.screen.failLock = true
        let coordinator = f.makeCoordinator()
        f.sample(-80); f.advance(6)
        coordinator.tick()
        XCTAssertEqual(coordinator.warning, .lockFailed)
        for _ in 0..<10 { coordinator.tick() }
        f.advance(9.999); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
        f.advance(0.001); f.screen.failLock = false
        coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 2)
        XCTAssertNil(coordinator.warning)
    }

    func test_unlockFailure_isReported_andNeverRetriedInSameEpisode() {
        let f = Fixture(); f.screen.failUnlock = true
        let coordinator = f.makeCoordinator()
        f.lockViaCoordinator(coordinator)
        f.sample(-30)
        coordinator.tick()
        XCTAssertEqual(coordinator.warning, .unlockFailed)
        f.screen.failUnlock = false
        for _ in 0..<10 { f.advance(30); f.sample(-30); coordinator.tick() }
        XCTAssertEqual(f.screen.unlockCalls, 1)
        XCTAssertEqual(coordinator.warning, .unlockFailed)
    }

    func test_manualUnlock_suppressesAutoLockFor60Seconds() {
        let f = Fixture(); f.screen.isLocked = true
        let coordinator = f.makeCoordinator()
        f.sample(-80); f.advance(6)
        coordinator.tick()
        f.screen.isLocked = false
        coordinator.tick()
        // Devices are seen near again, then leave within the 60 s suppression.
        f.sample(-30); coordinator.tick()
        f.sample(-80); f.advance(6); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 0)
        f.advance(53.999); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 0)
        f.advance(0.001); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_manualUnlock_statusReportsRemainingSuppression() {
        let f = Fixture(); f.screen.isLocked = true
        let coordinator = f.makeCoordinator()
        f.sample(-80); f.advance(6)
        coordinator.tick()
        XCTAssertNil(coordinator.status().suppression)
        f.screen.isLocked = false
        coordinator.tick()
        let s = coordinator.status().suppression
        XCTAssertEqual(s?.reason, .manualUnlock)
        XCTAssertEqual(s?.remaining ?? 0, 60, accuracy: 0.001)
        f.advance(20.5)
        XCTAssertEqual(coordinator.status().suppression?.remaining ?? 0, 39.5, accuracy: 0.001)
        f.advance(39.5)
        XCTAssertNil(coordinator.status().suppression)
    }

    func test_requestedSuppression_reportsRequestedReason() {
        let f = Fixture()
        let coordinator = f.makeCoordinator()
        coordinator.suppressAutoLock(until: f.now.addingTimeInterval(10))
        XCTAssertEqual(coordinator.status().suppression?.reason, .requested)
        XCTAssertEqual(coordinator.status().suppression?.remaining ?? 0, 10, accuracy: 0.001)
    }

    func test_coordinatorUnlock_doesNotStartManualSuppression() {
        let f = Fixture()
        let coordinator = f.makeCoordinator()
        f.lockViaCoordinator(coordinator)
        f.sample(-30); coordinator.tick()
        coordinator.tick()
        f.sample(-80); f.advance(6); coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
        XCTAssertEqual(f.screen.lockCalls, 2)
    }

    func test_manualUnlock_afterCoordinatorLock_isDetected() {
        let f = Fixture(); let coordinator = f.makeCoordinator()
        f.lockViaCoordinator(coordinator)
        f.screen.isLocked = false
        coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
        // Trackers restarted: the stale "away" state cannot re-lock after the suppression.
        f.advance(60); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_strictOffset_appliesOnlyForResolvedStrictMode() {
        for mode in [PlaceMode.normal, .strict] {
            let f = Fixture()
            f.settings.defaultMode = .strict
            f.settings.places = [PlaceProfile(name: "Current", routerMACs: ["aa:bb:cc:dd:ee:ff"], mode: mode)]
            f.router.mac = "aa:bb:cc:dd:ee:ff"
            let coordinator = f.makeCoordinator()
            coordinator.refreshRouterMAC()
            f.sample(-65); f.advance(6); coordinator.tick()
            XCTAssertEqual(f.screen.lockCalls, mode == .strict ? 1 : 0)
        }
    }

    func test_trackers_areIndependentAndUnknownIDsAreIgnored() {
        let f = Fixture()
        f.settings.devices.append(Fixture.device("watch", role: .group))
        let coordinator = f.makeCoordinator()
        f.sample(-80); f.sample(-30, id: "watch"); f.sample(-30, id: "unconfigured")
        f.advance(6); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
        coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 0)
        f.sample(-30); coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
    }

    func test_tick_withoutSamples_locksAfterGrace() {
        let f = Fixture(); let coordinator = f.makeCoordinator()
        f.advance(1_000); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_tick_locksAfterSignalTimeout() {
        let f = Fixture(); let coordinator = f.makeCoordinator()
        f.sample(-30); coordinator.tick()
        f.advance(121); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_bluetoothWarning_clearsWhenAvailableAgain() {
        let f = Fixture(); let coordinator = f.makeCoordinator()
        f.source.isAvailable = false; coordinator.tick()
        XCTAssertEqual(coordinator.warning, .bluetoothUnavailable)
        f.source.isAvailable = true; coordinator.tick()
        XCTAssertNil(coordinator.warning)
    }
}


extension CoordinatorTests {
    func test_bluetoothRecovery_dropsStaleSamplesAndRestartsGraceEveryTime() {
        let f = Fixture()
        f.settings.devices[0].thresholds.lostTimeout = 15
        let coordinator = f.makeCoordinator()
        for _ in 0..<2 {
            f.sample(-30); coordinator.tick()
            f.source.isAvailable = false; coordinator.tick()
            f.advance(20); coordinator.tick()
            f.source.isAvailable = true; coordinator.tick()
            XCTAssertNil(coordinator.warning)
            XCTAssertEqual(f.screen.lockCalls, 0)
            f.advance(14.999); coordinator.tick()
            XCTAssertEqual(f.screen.lockCalls, 0)
        }
        f.advance(0.001); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_initiallyUnavailable_startsGraceWhenBluetoothFirstBecomesAvailable() {
        let f = Fixture(); f.source.isAvailable = false
        let coordinator = f.makeCoordinator()
        f.advance(1_000); coordinator.tick()
        f.source.isAvailable = true; coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 0)
        f.advance(120); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_requiredNeverReports_groupAway_waitsForRequiredGrace() {
        let f = Fixture()
        f.settings.devices.append(Fixture.device("watch", role: .group))
        let coordinator = f.makeCoordinator()
        f.sample(-80, id: "watch"); f.advance(6); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 0)
        f.advance(114); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_requiredNeverReports_locksDespiteNearGroupAfterItsOwnGrace() {
        let f = Fixture()
        f.settings.devices[0].thresholds.lostTimeout = 15
        f.settings.devices.append(Fixture.device("watch", role: .group))
        let coordinator = f.makeCoordinator()
        f.sample(-30, id: "watch"); f.advance(14.999); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 0)
        f.advance(0.001); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_reportingRequiredNear_doesNotPreventAllGroupsAwayLock() {
        let f = Fixture()
        f.settings.devices.append(Fixture.device("watch", role: .group))
        let coordinator = f.makeCoordinator()
        f.sample(-30); f.sample(-80, id: "watch"); f.advance(6); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_lockNotReflected_retriesEveryTenSeconds_upToCap_thenWarns() {
        let f = Fixture(); f.screen.updatesLockState = false
        let coordinator = f.makeCoordinator()
        f.sample(-80); f.advance(6); coordinator.tick()
        for _ in 0..<10 { coordinator.tick() }
        f.advance(9.999); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
        f.advance(0.001); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 2)
        f.advance(10); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 3)
        XCTAssertNil(coordinator.warning)
        for _ in 0..<20 { f.advance(10); coordinator.tick() }
        XCTAssertEqual(f.screen.lockCalls, Coordinator.maxLockAttempts)
        XCTAssertEqual(coordinator.warning, .lockGaveUp)
    }

    func test_lockAttemptCap_resetsWhenDeviceReturns() {
        let f = Fixture(); f.screen.updatesLockState = false
        let coordinator = f.makeCoordinator()
        f.sample(-80); f.advance(6)
        for _ in 0..<5 { coordinator.tick(); f.advance(10) }
        XCTAssertEqual(f.screen.lockCalls, 3)
        f.sample(-30); coordinator.tick()
        XCTAssertNil(coordinator.warning)
        f.sample(-80); f.advance(6); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 4)
    }

    func test_unlockSubmittedButStillLocked_isAttemptedOnce_andWarns() {
        let f = Fixture()
        let coordinator = f.makeCoordinator()
        f.lockViaCoordinator(coordinator)
        f.screen.updatesLockState = false
        f.sample(-30); coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
        f.advance(4.999); coordinator.tick()
        XCTAssertNil(coordinator.warning)
        f.advance(0.001); coordinator.tick()
        XCTAssertEqual(coordinator.warning, .unlockLeftLocked)
        for _ in 0..<30 { f.advance(10); f.sample(-30); coordinator.tick() }
        XCTAssertEqual(f.screen.unlockCalls, 1)
        XCTAssertEqual(f.passwords.reads, 1)
    }

    func test_nextEpisode_allowsOneNewAttempt_afterObservedUnlockAndRelock() {
        let f = Fixture()
        let coordinator = f.makeCoordinator()
        f.lockViaCoordinator(coordinator)
        f.screen.updatesLockState = false
        f.sample(-30); coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
        // The user types the right password later (manual unlock), then the device leaves.
        f.advance(30); f.screen.isLocked = false; coordinator.tick()
        XCTAssertNil(coordinator.warning)
        f.sample(-30); coordinator.tick()
        f.advance(60); f.sample(-80); f.advance(6); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 2)
        f.screen.isLocked = true; coordinator.tick()
        f.screen.updatesLockState = true
        f.sample(-30); coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 2)
        XCTAssertFalse(f.screen.isLocked)
    }

    func test_unlockNotAttempted_retriesAfterCooldown_andWarnsAfterRepeatedSkips() {
        let f = Fixture()
        let coordinator = f.makeCoordinator()
        f.lockViaCoordinator(coordinator)
        f.screen.unlockOutcome = .notAttempted
        f.sample(-30); coordinator.tick()
        f.advance(9.999); coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
        f.advance(0.001); coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 2)
        XCTAssertNil(coordinator.warning)
        f.advance(10); coordinator.tick()
        XCTAssertEqual(coordinator.warning, .unlockSkipped)
        f.screen.unlockOutcome = .submitted
        f.advance(10); coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 4)
        XCTAssertFalse(f.screen.isLocked)
    }

    func test_unlockAbandoned_countsAsTheEpisodeAttempt() {
        let f = Fixture()
        let coordinator = f.makeCoordinator()
        f.lockViaCoordinator(coordinator)
        f.screen.unlockOutcome = .abandoned
        f.sample(-30); coordinator.tick()
        for _ in 0..<5 { f.advance(10); f.sample(-30); coordinator.tick() }
        XCTAssertEqual(f.screen.unlockCalls, 1)
    }

    func test_observedScreenChange_allowsAttemptBeforeCooldownExpires() {
        let f = Fixture(); f.screen.failLock = true
        let coordinator = f.makeCoordinator()
        f.sample(-80); f.advance(6); coordinator.tick()
        f.screen.isLocked = true; f.sample(-30); coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
    }

    func test_tick_neverLooksUpRouter_andUsesDefaultUntilExplicitRefresh() {
        let f = Fixture(); f.router.mac = "aa:bb:cc:dd:ee:ff"
        let coordinator = f.makeCoordinator()
        f.lockViaCoordinator(coordinator)
        XCTAssertEqual(f.screen.lockCalls, 1)
        XCTAssertEqual(f.router.calls, 0)
        coordinator.refreshRouterMAC()
        XCTAssertEqual(f.router.calls, 1)
        f.sample(-30); coordinator.tick()
        XCTAssertEqual(f.screen.unlockCalls, 0)
        XCTAssertEqual(f.router.calls, 1)
    }

    func test_nilRouterRefresh_retainsHomeFor300SecondsSinceLastSuccess() {
        let f = Fixture(); f.router.mac = "aa:bb:cc:dd:ee:ff"
        let coordinator = f.makeCoordinator()
        coordinator.refreshRouterMAC()
        f.router.mac = nil
        f.advance(299); coordinator.refreshRouterMAC(); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 0)
        f.advance(1); coordinator.refreshRouterMAC(); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 0)
        f.advance(1); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
        XCTAssertEqual(f.router.calls, 3)
    }

    func test_successfulRouterRefresh_replacesHomeImmediately() {
        let f = Fixture(); f.router.mac = "aa:bb:cc:dd:ee:ff"
        let coordinator = f.makeCoordinator(); coordinator.refreshRouterMAC()
        f.advance(6); f.router.mac = "00:11:22:33:44:55"
        coordinator.refreshRouterMAC()
        f.sample(-80); f.advance(6); coordinator.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }
}


extension CoordinatorTests {
    func test_tick_completesWhileBackgroundRouterRefreshIsBlocked() {
        final class BlockingRouter: RouterMACProviding {
            let started = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            func currentRouterMAC() -> String? {
                started.signal()
                _ = release.wait(timeout: .now() + 5)
                return "aa:bb:cc:dd:ee:ff"
            }
        }
        let f = Fixture(); let router = BlockingRouter()
        let now = f.now
        let coordinator = Coordinator(settings: f.settings, source: f.source,
                                      screen: f.screen, router: router,
                                      passwords: f.passwords, clock: { now })
        f.sample(-30)
        let refreshed = expectation(description: "background lookup completed")
        DispatchQueue.global().async {
            coordinator.refreshRouterMAC()
            refreshed.fulfill()
        }
        XCTAssertEqual(router.started.wait(timeout: .now() + 1), .success)
        let ticked = expectation(description: "tick completes without waiting for lookup")
        DispatchQueue.global().async {
            coordinator.tick()
            ticked.fulfill()
        }
        wait(for: [ticked], timeout: 1)
        router.release.signal()
        wait(for: [refreshed], timeout: 1)
    }

    func test_updateSettings_keepsSuppression() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.sample(-80); f.advance(6)
        c.suppressAutoLock(until: f.now.addingTimeInterval(60))
        c.updateSettings(f.settings)
        c.tick()
        XCTAssertEqual(f.screen.lockCalls, 0)
    }

    func test_updateSettings_unchangedDeviceKeepsSamples() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.sample(-50)
        c.updateSettings(f.settings)
        XCTAssertEqual(c.status().devices.first?.rssi, -50)
    }

    func test_updateSettings_changedDeviceIsReset_addedDeviceStarts() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.sample(-50)
        var s = f.settings
        s.devices[0].thresholds.lockRSSI = -60
        s.devices.append(Fixture.device("watch"))
        c.updateSettings(s)
        let st = c.status()
        XCTAssertNil(st.devices.first { $0.id == "phone" }?.rssi)
        XCTAssertNil(st.devices.first { $0.id == "watch" }?.rssi)
        f.sample(-55, id: "watch")
        XCTAssertEqual(c.status().devices.first { $0.id == "watch" }?.rssi, -55)
    }
}


// MARK: - Final-review fixes

extension CoordinatorTests {
    // Finding 2: manual / external locks are not auto-undone.

    func test_manualLock_isNotAutoUnlocked_whileDevicesStayNear() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.sample(-30); c.tick()
        c.noteManualLock(); f.screen.isLocked = true
        for _ in 0..<10 { f.advance(5); f.sample(-30); c.tick() }
        XCTAssertEqual(f.screen.unlockCalls, 0)
        XCTAssertEqual(f.passwords.reads, 0)
    }

    func test_manualLock_autoUnlocksOnlyAfterSeenAwayThenNear() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.sample(-30); c.tick()
        c.noteManualLock(); f.screen.isLocked = true; c.tick()
        f.sample(-80); f.advance(6); c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 0)
        f.sample(-30); c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
    }

    func test_neverUnlockManualLocks_manualLockStaysLockedAfterAwayThenNear() {
        let f = Fixture(); f.settings.neverUnlockManualLocks = true
        let c = f.makeCoordinator()
        f.sample(-30); c.tick()
        c.noteManualLock(); f.screen.isLocked = true; c.tick()
        f.sample(-80); f.advance(6); c.tick()
        f.sample(-30); c.tick()
        for _ in 0..<5 { f.advance(5); f.sample(-30); c.tick() }
        XCTAssertEqual(f.screen.unlockCalls, 0)
        // User unlocks manually; a later auto-lock still auto-unlocks.
        f.screen.isLocked = false; f.advance(1); c.tick()
        f.advance(61); f.sample(-30); c.tick()
        f.sample(-80); f.advance(6); c.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
        c.tick()
        f.sample(-30); c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
    }

    func test_neverUnlockManualLocks_false_keepsExistingBehavior() {
        let f = Fixture(); f.settings.neverUnlockManualLocks = false
        let c = f.makeCoordinator()
        f.sample(-30); c.tick()
        c.noteManualLock(); f.screen.isLocked = true; c.tick()
        f.sample(-80); f.advance(6); c.tick()
        f.sample(-30); c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
    }

    func test_externalLock_whileDevicesNear_isNotAutoUnlocked() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.sample(-30); c.tick()
        f.screen.isLocked = true
        for _ in 0..<5 { f.advance(5); f.sample(-30); c.tick() }
        XCTAssertEqual(f.screen.unlockCalls, 0)
    }

    func test_lockPresentAtLaunch_isNotAutoUnlocked() {
        let f = Fixture(); f.screen.isLocked = true
        let c = f.makeCoordinator()
        for _ in 0..<5 { f.sample(-30); c.tick(); f.advance(5) }
        XCTAssertEqual(f.screen.unlockCalls, 0)
    }

    func test_externalLock_afterRequiredSeenAway_isAutoUnlocked() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.sample(-30); c.tick()
        f.screen.isLocked = true
        f.sample(-80); f.advance(6); c.tick()
        f.sample(-30); c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
    }

    func test_manualLockNote_expires_soLaterLockIsJudgedByAbsence() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.sample(-30); c.tick()
        c.noteManualLock()
        f.advance(11); f.sample(-30); c.tick()   // manual lock never happened
        f.sample(-80); f.advance(6); c.tick()     // coordinator locks
        XCTAssertEqual(f.screen.lockCalls, 1)
        c.tick()
        f.sample(-30); c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
    }

    // Finding 3: after a reset, unknown becomes near only at unlockRSSI while locked.

    func test_afterReset_whileLocked_unknownNeedsUnlockRSSI() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.lockViaCoordinator(c)
        c.beginObservationWindow()
        f.sample(-55); c.tick()
        XCTAssertEqual(c.status().devices.first?.presence, .unknown)
        XCTAssertEqual(f.screen.unlockCalls, 0)
        f.sample(-44); c.tick()
        XCTAssertEqual(c.status().devices.first?.presence, .near)
    }

    // Finding 4: wake / launch observation window.

    func test_observationWindow_neverLocksDuringGrace() {
        let f = Fixture(); let c = f.makeCoordinator()
        c.beginObservationWindow()
        c.refreshRouterMAC()
        f.sample(-80); f.advance(6); c.tick()
        f.advance(113.999); f.sample(-80); c.tick()
        XCTAssertEqual(f.screen.lockCalls, 0)
        f.advance(0.001); c.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_observationWindow_dropsStaleSamplesFromBeforeSleep() {
        let f = Fixture()
        f.settings.devices[0].thresholds.lostTimeout = 15
        let c = f.makeCoordinator()
        f.sample(-30); c.tick()
        f.advance(3_600)  // asleep: no ticks, no samples
        c.beginObservationWindow()
        f.router.mac = "00:11:22:33:44:55"; c.refreshRouterMAC()
        c.tick()
        XCTAssertEqual(f.screen.lockCalls, 0)
        XCTAssertEqual(c.status().devices.first?.presence, .unknown)
    }

    func test_observationWindow_waitsForFreshRouterBeforeDecisions() {
        let f = Fixture()   // Home is suspended
        let c = f.makeCoordinator()
        f.lockViaCoordinator(c)
        c.beginObservationWindow()
        f.sample(-30); c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 0)   // no router result yet
        f.router.mac = nil
        XCTAssertFalse(c.refreshRouterMAC())
        c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 0)   // nil does not count as fresh
        f.router.mac = "00:11:22:33:44:55"
        XCTAssertTrue(c.refreshRouterMAC())
        c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
    }

    func test_observationWindow_invalidatesRouterCache_andUsesFreshHome() {
        let f = Fixture(); f.router.mac = "aa:bb:cc:dd:ee:ff"
        let c = f.makeCoordinator()
        f.router.mac = "00:11:22:33:44:55"; c.refreshRouterMAC()
        c.beginObservationWindow()
        XCTAssertNil(c.status().routerMAC)
        f.router.mac = "aa:bb:cc:dd:ee:ff"; c.refreshRouterMAC()
        XCTAssertEqual(c.status().placeMode, .suspended)
        f.advance(200); c.tick()   // past grace, cache still valid
        XCTAssertEqual(f.screen.lockCalls, 0)
    }

    func test_routerLookupStartedBeforeWindow_isDiscarded() {
        final class SlowRouter: RouterMACProviding {
            var onLookup: (() -> Void)?
            func currentRouterMAC() -> String? { onLookup?(); return "aa:bb:cc:dd:ee:ff" }
        }
        let f = Fixture(); let router = SlowRouter()
        let c = Coordinator(settings: f.settings, source: f.source, screen: f.screen,
                            router: router, passwords: f.passwords, clock: { [unowned f] in f.now })
        router.onLookup = { c.beginObservationWindow() }
        XCTAssertFalse(c.refreshRouterMAC())
        XCTAssertNil(c.status().routerMAC)
    }

    func test_observationWindow_decidesAfterGraceEvenWithoutRouter() {
        let f = Fixture(); let c = f.makeCoordinator()
        c.beginObservationWindow()
        f.advance(120); c.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    // Finding 8: manual unlock restarts observation.

    func test_manualUnlock_pocketedPhoneBetweenThresholds_doesNotRelock() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.lockViaCoordinator(c)
        f.screen.isLocked = false; c.tick()  // manual unlock
        for _ in 0..<60 { f.advance(5); f.sample(-55); c.tick() }
        XCTAssertEqual(f.screen.lockCalls, 1)
        XCTAssertEqual(c.status().devices.first?.presence, .near)
    }

    func test_manualUnlock_autoLockStaysOffUntilDeviceSeenNear() {
        let f = Fixture()
        f.settings.devices[0].thresholds.lostTimeout = 15
        let c = f.makeCoordinator()
        f.lockViaCoordinator(c)
        f.screen.isLocked = false; c.tick()
        f.advance(300); c.tick()   // never reports: unknown -> away after grace
        XCTAssertEqual(f.screen.lockCalls, 1)
        f.sample(-30); c.tick()
        f.sample(-80); f.advance(6); c.tick()
        XCTAssertEqual(f.screen.lockCalls, 2)
    }

    // Finding 1(c): lock-state hints.

    func test_unlockedHint_preventsUnlockWhilePolledStateLags() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.lockViaCoordinator(c)
        c.noteScreenLockHint(locked: false)
        f.sample(-30); c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 0)
    }

    func test_lockedHint_startsEpisodeBeforePolledStateUpdates() {
        let f = Fixture(); f.screen.updatesLockState = false
        let c = f.makeCoordinator()
        f.sample(-80); f.advance(6); c.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
        c.noteScreenLockHint(locked: true)
        c.tick()
        f.advance(10); c.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)   // no re-lock while the hint says locked
    }

    func test_hintExpires_whenPolledStateDisagreesTooLong() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.sample(-30); c.tick()
        c.noteScreenLockHint(locked: true)
        f.advance(11); f.sample(-80); f.advance(6); c.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    // MARK: - Pre-release fixes (2026-11-30)

    private func makeWakeFixture(neverUnlockManual: Bool = false) -> (Fixture, Coordinator) {
        let f = Fixture(); f.settings.neverUnlockManualLocks = neverUnlockManual
        f.router.mac = "11:22:33:44:55:66"
        let c = f.makeCoordinator()
        c.sleepGapThreshold = 5
        return (f, c)
    }

    /// Ticks every second for `seconds`, feeding `rssi` (nil = no sample).
    private func run(_ f: Fixture, _ c: Coordinator, seconds: Int, rssi: Int?) {
        for _ in 0..<seconds {
            f.advance(1)
            if let rssi { f.sample(rssi) }
            c.tick()
        }
    }

    func test_tickGap_unlockedAtWake_staleSamplesDoNotLock() {
        let (f, c) = makeWakeFixture()
        f.sample(-30); c.tick()
        f.advance(3600); c.tick()           // first tick after sleep: last sample is stale
        run(f, c, seconds: 10, rssi: nil)
        XCTAssertEqual(f.screen.lockCalls, 0)
        run(f, c, seconds: 10, rssi: -30)   // re-observed near
        XCTAssertEqual(f.screen.lockCalls, 0)
    }

    func test_tickGap_lockPresentAtWake_isManualForNeverUnlockManualLocks() {
        let (f, c) = makeWakeFixture(neverUnlockManual: true)
        f.sample(-30); c.tick()
        f.screen.isLocked = true            // lid closed: locked while asleep
        f.advance(3600); c.tick()
        c.refreshRouterMAC()
        run(f, c, seconds: 8, rssi: -80)    // even a real absence does not make it eligible
        run(f, c, seconds: 5, rssi: -30)
        XCTAssertEqual(f.screen.unlockCalls, 0)
        XCTAssertEqual(f.passwords.reads, 0)
    }

    func test_tickGap_lockPresentAtWake_withoutSetting_needsAbsenceThenNear() {
        let (f, c) = makeWakeFixture(neverUnlockManual: false)
        f.sample(-30); c.tick()
        f.screen.isLocked = true
        f.advance(3600); c.tick()
        c.refreshRouterMAC()
        run(f, c, seconds: 5, rssi: -30)    // stale "away" from sleep must not count
        XCTAssertEqual(f.screen.unlockCalls, 0)
        run(f, c, seconds: 8, rssi: -80)
        run(f, c, seconds: 2, rssi: -30)
        XCTAssertEqual(f.screen.unlockCalls, 1)
    }

    func test_coordinatorLockBeforeSleep_staysAutoUnlockable() {
        let (f, c) = makeWakeFixture(neverUnlockManual: true)
        f.lockViaCoordinator(c)
        c.noteWillSleep()
        f.advance(3600); c.tick()
        c.noteDidWake()
        c.refreshRouterMAC()
        run(f, c, seconds: 2, rssi: -30)
        XCTAssertEqual(f.screen.unlockCalls, 1)
    }

    func test_willSleep_suspendsDecisions_untilWake() {
        let (f, c) = makeWakeFixture()
        f.sample(-30); c.tick()
        c.noteWillSleep()
        run(f, c, seconds: 10, rssi: -80)
        XCTAssertEqual(f.screen.lockCalls, 0)
        c.noteDidWake()
        run(f, c, seconds: 10, rssi: -80)   // grace period after wake (lostTimeout 120 s)
        XCTAssertEqual(f.screen.lockCalls, 0)
        c.refreshRouterMAC()
        run(f, c, seconds: 2, rssi: -80)
        XCTAssertEqual(f.screen.lockCalls, 0) // still inside the lock grace window
        run(f, c, seconds: 120, rssi: -80)
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_sessionInactive_suspendsDecisions() {
        let (f, c) = makeWakeFixture()
        f.lockViaCoordinator(c)
        c.noteSessionActive(false)
        run(f, c, seconds: 5, rssi: -30)
        XCTAssertEqual(f.screen.unlockCalls, 0)
        XCTAssertEqual(f.passwords.reads, 0)
        c.noteSessionActive(true)
        c.refreshRouterMAC()
        run(f, c, seconds: 2, rssi: -30)
        XCTAssertEqual(f.screen.unlockCalls, 1) // the coordinator's own episode is kept
    }

    func test_passwordInaccessible_warns_thenRecovers() {
        let f = Fixture(); let c = f.makeCoordinator()
        f.passwords.inaccessible = true
        f.lockViaCoordinator(c)
        f.sample(-30); c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 0)
        XCTAssertEqual(c.warning, .passwordUnavailable)
        c.tick()
        XCTAssertEqual(f.passwords.reads, 1)    // cooldown: no Keychain read every tick
        f.passwords.inaccessible = false
        f.advance(Coordinator.attemptCooldown); f.sample(-30); c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 1)
        XCTAssertNil(c.warning)
    }

    func test_passwordNotFound_noWarning() {
        let f = Fixture(); f.passwords.value = nil
        let c = f.makeCoordinator()
        f.lockViaCoordinator(c)
        f.sample(-30); c.tick()
        XCTAssertEqual(f.screen.unlockCalls, 0)
        XCTAssertNil(c.warning)
    }

    func test_unlockInFlight_blocksDecisions_untilCompletion() {
        let f = Fixture()
        var pending: (() -> Void)?
        let c = Coordinator(settings: f.settings, source: f.source, screen: f.screen, router: f.router,
                            passwords: f.passwords, clock: { [unowned f] in f.now },
                            performUnlock: { work, completion in pending = { completion(work()) } })
        c.sleepGapThreshold = .greatestFiniteMagnitude
        f.lockViaCoordinator(c)
        f.sample(-30); c.tick()
        XCTAssertNotNil(pending)
        XCTAssertEqual(f.screen.unlockCalls, 0)     // typing has not run yet
        for _ in 0..<5 { f.advance(1); f.sample(-30); c.tick() }
        XCTAssertEqual(f.passwords.reads, 0)        // read happens inside the off-queue work
        pending?(); pending = nil
        XCTAssertEqual(f.passwords.reads, 1)        // still one attempt
        XCTAssertEqual(f.screen.unlockCalls, 1)
        c.tick()                                    // unlock attributed to the coordinator
        f.sample(-80); f.advance(6); c.tick()
        XCTAssertEqual(f.screen.lockCalls, 2)       // no manual-unlock suppression
        XCTAssertNil(pending)
    }

    func test_unlockInFlight_notAttempted_allowsRetryAfterCooldown() {
        let f = Fixture(); f.screen.unlockOutcome = .notAttempted
        var pending: (() -> Void)?
        let c = Coordinator(settings: f.settings, source: f.source, screen: f.screen, router: f.router,
                            passwords: f.passwords, clock: { [unowned f] in f.now },
                            performUnlock: { work, completion in pending = { completion(work()) } })
        c.sleepGapThreshold = .greatestFiniteMagnitude
        f.lockViaCoordinator(c)
        f.sample(-30); c.tick()
        pending?(); pending = nil
        f.advance(1); f.sample(-30); c.tick()
        XCTAssertNil(pending)
        f.advance(Coordinator.attemptCooldown); f.sample(-30); c.tick()
        XCTAssertNotNil(pending)
    }

    // MARK: - Link drops (field data 2026-12-15)

    /// Connect-mode phone next to the Mac whose GATT link drops for longer than lostTimeout;
    /// advertisement samples (same id) keep arriving at ~1 Hz while reconnecting.
    func test_advertisementFallbackSamples_keepDeviceNearWhileLinkIsDown() {
        let f = Fixture()
        f.settings.devices[0].thresholds = DeviceThresholds(lockDelay: 5, lostTimeout: 10, smoothing: 5)
        let c = f.makeCoordinator()
        c.sleepGapThreshold = 5
        for _ in 0..<8 { f.advance(0.25); f.sample(-42); c.tick() }   // connected, 4 Hz reads
        XCTAssertEqual(c.status().devices.first?.presence, .near)
        for second in 0..<60 {                                        // link down for 60 s
            for quarter in 0..<4 {
                f.advance(0.25)
                if quarter == 0 { f.sample(second % 2 == 0 ? -44 : -47) }
                c.tick()
                XCTAssertEqual(c.status().devices.first?.presence, .near)
            }
        }
        XCTAssertEqual(f.screen.lockCalls, 0)
    }

    func test_reconnectGap_doesNotResetTracker() {
        let f = Fixture()
        f.settings.devices[0].thresholds = DeviceThresholds(lockDelay: 5, lostTimeout: 10, smoothing: 5)
        let c = f.makeCoordinator()
        c.sleepGapThreshold = 5
        var resets: [String] = []
        c.onTrackersReset = { resets.append($0) }
        for _ in 0..<8 { f.advance(0.25); f.sample(-42); c.tick() }
        // Link drops for 3 s with no samples, then reconnects.
        for _ in 0..<12 {
            f.advance(0.25); c.tick()
            XCTAssertEqual(c.status().devices.first?.presence, .near)
            XCTAssertEqual(c.status().devices.first?.rssi, -42)
        }
        f.advance(0.25); f.sample(-43); c.tick()
        XCTAssertEqual(c.status().devices.first?.presence, .near)
        XCTAssertEqual(resets, [])
    }

    func test_sessionBlipAndSpuriousWake_doNotResetTrackers() {
        let f = Fixture()
        let c = f.makeCoordinator()
        c.sleepGapThreshold = 5
        var resets: [String] = []
        c.onTrackersReset = { resets.append($0) }
        f.sample(-42); c.tick()
        c.noteSessionActive(false); f.advance(0.25); c.tick()
        c.noteSessionActive(true)
        c.noteDidWake()                     // no willSleep, ticks never stopped
        XCTAssertEqual(c.status().devices.first?.rssi, -42)
        XCTAssertEqual(resets, [])
        // A real sleep still starts a fresh window.
        c.noteWillSleep(); f.advance(30); c.noteDidWake()
        XCTAssertEqual(resets, ["wake"])
        XCTAssertNil(c.status().devices.first?.rssi)
    }

    // MARK: disconnect grace

    private func graceFixture() -> (Fixture, Coordinator, [(String, Bool, TimeInterval?)]) {
        let f = Fixture()
        f.settings.devices = [DeviceConfig(id: "phone", name: "phone", role: .required, tracking: .connect,
                                           thresholds: DeviceThresholds(lockRSSI: -80, unlockRSSI: -60,
                                                                        lockDelay: 5, lostTimeout: 5, smoothing: 1))]
        let c = f.makeCoordinator()
        return (f, c, [])
    }

    func test_linkDropWhileNear_doesNotLockWithinGrace_thenLocks() {
        let (f, c, _) = graceFixture()
        var events: [(String, Bool, TimeInterval?)] = []
        c.onLinkChange = { events.append(($0, $1, $2)) }
        f.advance(6) // past launch grace (lostTimeout 5 s)
        f.sample(-39); c.tick()
        f.source.onLinkChange?("phone", false, f.now)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.1, false)
        XCTAssertEqual(events.first?.2, 30)
        for _ in 0..<29 { f.advance(1); c.tick() }
        XCTAssertEqual(f.screen.lockCalls, 0)
        XCTAssertEqual(c.status().devices.first?.presence, .near)
        f.advance(2); c.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_linkDropWhileNear_reconnectResumesSamples_noLock() {
        let (f, c, _) = graceFixture()
        f.advance(6)
        f.sample(-39); c.tick()
        f.source.onLinkChange?("phone", false, f.now)
        for _ in 0..<10 { f.advance(1); c.tick() }
        f.source.onLinkChange?("phone", true, f.now)
        for _ in 0..<20 { f.advance(1); f.sample(-40); c.tick() }
        XCTAssertEqual(f.screen.lockCalls, 0)
    }

    func test_linkDropWhileWeak_locksAfterLostTimeout() {
        let (f, c, _) = graceFixture()
        f.advance(6)
        f.sample(-79); c.tick()
        f.sample(-85); c.tick()    // weak (<= lock threshold) before the drop
        var grace: TimeInterval? = -1
        c.onLinkChange = { _, _, g in grace = g }
        f.source.onLinkChange?("phone", false, f.now)
        XCTAssertNil(grace)
        f.advance(5.5); c.tick()
        XCTAssertEqual(f.screen.lockCalls, 1)
    }

    func test_passwordReadRunsInsideUnlockWork() {
        let f = Fixture()
        var pending: [() -> Void] = []
        let c = Coordinator(settings: f.settings, source: f.source, screen: f.screen, router: f.router,
                            passwords: f.passwords, clock: { f.now },
                            performUnlock: { work, completion in pending.append { completion(work()) } })
        c.sleepGapThreshold = .greatestFiniteMagnitude
        f.lockViaCoordinator(c)
        f.sample(-30); c.tick()
        XCTAssertEqual(f.passwords.reads, 0) // not read on the coordinator context
        XCTAssertEqual(pending.count, 1)
        pending.removeFirst()()
        XCTAssertEqual(f.passwords.reads, 1)
        XCTAssertEqual(f.screen.unlockCalls, 1)
    }
}
