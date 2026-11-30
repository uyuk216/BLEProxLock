import XCTest
@testable import ProxCore

final class MediaCoordinatorTests: XCTestCase {
    private final class Source: SignalSource {
        var isAvailable = true
        var onSample: ((String, Int, Date) -> Void)?
    }
    private final class Screen: ScreenControlling {
        var isLocked = false
        var lockCalls = 0, unlockCalls = 0
        func lock() throws { lockCalls += 1; isLocked = true }
        func unlock(password: String) throws -> UnlockOutcome { unlockCalls += 1; isLocked = false; return .submitted }
    }
    private final class Router: RouterMACProviding {
        var mac: String?
        func currentRouterMAC() -> String? { mac }
    }
    private final class Passwords: PasswordStore {
        func load() -> PasswordLoad { .found("test-only-password") }
        var isRegistered: Bool { true }
        func write(_ p: String) throws {}
        func clear() throws {}
    }
    private final class Media: MediaControlling {
        var playing: Bool? = true
        var pauses = 0, plays = 0
        func pause() { pauses += 1; playing = false }
        func play() { plays += 1; playing = true }
        var isPlaying: Bool? { playing }
    }

    private final class F {
        var now = Date(timeIntervalSince1970: 1_000)
        let source = Source(), screen = Screen(), router = Router(), media = Media()
        let coordinator: Coordinator
        init(away: AwayAction = .lock, near: NearAction = .unlock, home: Bool = false, playing: Bool? = true) {
            media.playing = playing
            let device = DeviceConfig(id: "phone", name: "phone", role: .required, tracking: .connect,
                                      thresholds: DeviceThresholds(lockDelay: 5, lostTimeout: 120, smoothing: 1))
            let settings = AppSettings(devices: [device],
                                       places: [PlaceProfile(name: "Home", routerMACs: ["aa:bb:cc:dd:ee:ff"], mode: .suspended)],
                                       defaultMode: .normal, strictOffsetDB: 10, awayAction: away, nearAction: near)
            var clockNow: () -> Date = { Date() }
            let nowRef = Box()
            clockNow = { nowRef.now }
            coordinator = Coordinator(settings: settings, source: source, screen: screen, router: router,
                                      passwords: Passwords(), clock: clockNow, media: media)
            box = nowRef
            coordinator.sleepGapThreshold = .greatestFiniteMagnitude
            if home { router.mac = "aa:bb:cc:dd:ee:ff"; coordinator.refreshRouterMAC() }
        }
        final class Box { var now = Date(timeIntervalSince1970: 1_000) }
        let box: Box
        func advance(_ s: TimeInterval) { box.now = box.now.addingTimeInterval(s) }
        func sample(_ rssi: Int) { source.onSample?("phone", rssi, box.now) }
        func goAway() { sample(-80); advance(6); coordinator.tick(); coordinator.tick() }
        func ticks(_ n: Int) { for _ in 0..<n { advance(1); sample(-80); coordinator.tick() } }
        func comeBack() { sample(-30); coordinator.tick(); coordinator.tick() }
    }

    func test_defaults_neverTouchMedia() {
        let f = F()
        f.goAway()
        XCTAssertEqual(f.screen.lockCalls, 1)
        f.comeBack()
        XCTAssertEqual(f.screen.unlockCalls, 1)
        XCTAssertEqual(f.media.pauses + f.media.plays, 0)
    }

    func test_lockAndPause_pausesOnceThenLocks() {
        let f = F(away: .lockAndPause)
        f.goAway(); f.ticks(5)
        XCTAssertEqual(f.media.pauses, 1)
        XCTAssertEqual(f.screen.lockCalls, 1)
        f.comeBack()
        XCTAssertEqual(f.screen.unlockCalls, 1)
        XCTAssertEqual(f.media.plays, 0) // nearAction .unlock never plays
    }

    func test_pauseOnly_pausesOnce_neverLocks_resumesOnReturn() {
        let f = F(away: .pauseOnly, near: .playOnly)
        f.goAway(); f.ticks(20)
        XCTAssertEqual(f.media.pauses, 1)
        XCTAssertEqual(f.screen.lockCalls, 0)
        f.comeBack()
        XCTAssertEqual(f.media.plays, 1)
        f.comeBack()
        XCTAssertEqual(f.media.plays, 1)
        // A new away episode pauses again.
        f.goAway()
        XCTAssertEqual(f.media.pauses, 2)
    }

    func test_playOnly_doesNotUnlock_butResumes() {
        let f = F(away: .lockAndPause, near: .playOnly)
        f.goAway()
        XCTAssertTrue(f.screen.isLocked)
        f.comeBack()
        XCTAssertEqual(f.screen.unlockCalls, 0)
        XCTAssertEqual(f.media.plays, 1)
    }

    func test_unlockAndPlay_playsAfterUnlock_onlyIfWePaused() {
        let f = F(away: .lockAndPause, near: .unlockAndPlay)
        f.goAway(); f.comeBack()
        XCTAssertEqual(f.screen.unlockCalls, 1)
        XCTAssertEqual(f.media.plays, 1)

        let g = F(away: .lock, near: .unlockAndPlay)
        g.goAway(); g.comeBack()
        XCTAssertEqual(g.screen.unlockCalls, 1)
        XCTAssertEqual(g.media.plays, 0)
    }

    func test_suspendedPlace_pausesWithoutLocking_andResumes() {
        for near in [NearAction.unlockAndPlay, .playOnly] {
            let f = F(away: .lockAndPause, near: near, home: true)
            f.goAway(); f.ticks(5)
            XCTAssertEqual(f.media.pauses, 1)
            XCTAssertEqual(f.screen.lockCalls, 0)
            f.comeBack()
            XCTAssertEqual(f.media.plays, 1)
            XCTAssertEqual(f.screen.unlockCalls, 0)
        }
    }

    func test_suspendedPlace_lockAction_touchesNothing() {
        let f = F(away: .lock, near: .unlockAndPlay, home: true)
        f.goAway(); f.comeBack()
        XCTAssertEqual(f.media.pauses + f.media.plays + f.screen.lockCalls, 0)
    }

    func test_notPlaying_noPause_noLaterPlay() {
        let f = F(away: .pauseOnly, near: .playOnly, playing: false)
        f.goAway(); f.comeBack()
        XCTAssertEqual(f.media.pauses, 0)
        XCTAssertEqual(f.media.plays, 0)
    }

    /// Unknown state (macOS 13, or the CoreAudio query failed): never pause, so nothing is
    /// ever resumed that the user had not been playing.
    func test_unknownPlayingState_neverPausesOrResumes() {
        for near in [NearAction.playOnly, .unlockAndPlay] {
            let f = F(away: .lockAndPause, near: near, playing: nil)
            f.goAway(); f.ticks(5)
            XCTAssertEqual(f.media.pauses, 0)
            f.media.playing = nil
            f.comeBack()
            XCTAssertEqual(f.media.plays, 0)
        }
    }

    /// Paused media the user left (isPlaying false at departure) is not resumed on return,
    /// even if the state reads as unknown later.
    func test_pausedByUser_notResumed() {
        let f = F(away: .pauseOnly, near: .playOnly, playing: false)
        f.goAway(); f.ticks(5)
        f.media.playing = nil
        f.comeBack()
        XCTAssertEqual(f.media.pauses + f.media.plays, 0)
    }

    func test_oldSettingsJSON_decodesToDefaults() throws {
        let json = #"{"schemaVersion":1,"devices":[],"places":[],"defaultMode":"normal","strictOffsetDB":10}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.awayAction, .lock)
        XCTAssertEqual(s.nearAction, .unlock)
        let round = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(
            AppSettings(devices: [], places: [], defaultMode: .normal, strictOffsetDB: 0,
                        awayAction: .pauseOnly, nearAction: .playOnly)))
        XCTAssertEqual(round.awayAction, .pauseOnly)
        XCTAssertEqual(round.nearAction, .playOnly)
    }
}
