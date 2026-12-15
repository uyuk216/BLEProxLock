import Foundation

public protocol SignalSource {
    var isAvailable: Bool { get }
    var onSample: ((String, Int, Date) -> Void)? { get set }
    /// Connect-mode link state changes: (device id, link up, time). Optional.
    var onLinkChange: ((String, Bool, Date) -> Void)? { get set }
}

public extension SignalSource {
    var onLinkChange: ((String, Bool, Date) -> Void)? {
        get { nil }
        set {}
    }
}

/// Result of an unlock request that did not throw.
public enum UnlockOutcome: Equatable {
    /// The password and Return were delivered.
    case submitted
    /// Aborted before any password character was typed (screen not locked / login window
    /// not frontmost). Safe to try again later.
    case notAttempted
    /// Aborted after typing started but before Return.
    case abandoned
}

public protocol ScreenControlling {
    var isLocked: Bool { get }
    func lock() throws
    func unlock(password: String) throws -> UnlockOutcome
}

/// Media playback control. `isPlaying` is nil when the state is unknown.
public protocol MediaControlling {
    func pause()
    func play()
    var isPlaying: Bool? { get }
}

/// Does nothing; the default so media is never touched unless a controller is injected.
public struct NoMediaControl: MediaControlling {
    public init() {}
    public func pause() {}
    public func play() {}
    public var isPlaying: Bool? { false }
}

public enum CoordinatorWarning: Equatable {
    case bluetoothUnavailable
    case lockFailed
    /// Lock was requested `maxLockAttempts` times but the screen never became locked.
    case lockGaveUp
    case unlockFailed
    /// An unlock attempt was made but the screen is still locked (e.g. wrong password).
    case unlockLeftLocked
    /// Unlock was skipped repeatedly because the lock screen could not be confirmed.
    case unlockSkipped
    /// A password is stored but cannot be read without user interaction (re-register it).
    case passwordUnavailable
}

/// Runs the (slow) unlock typing sequence. `work` may run on another serial queue; `completion`
/// must be called on the Coordinator's serial context. The default runs both synchronously.
public typealias UnlockPerformer = (
    _ work: @escaping () -> Result<UnlockOutcome, Error>,
    _ completion: @escaping (Result<UnlockOutcome, Error>) -> Void
) -> Void

public struct DeviceStatus {
    public let id: String
    public let role: Role
    public let rssi: Int?
    public let presence: Presence
}

/// Why auto-lock is paused for a while.
public enum AutoLockSuppressionReason: Equatable {
    /// The user unlocked by hand (Coordinator.manualUnlockSuppression).
    case manualUnlock
    /// suppressAutoLock(until:) called from outside.
    case requested
}

public struct AutoLockSuppression: Equatable {
    public let reason: AutoLockSuppressionReason
    public let until: Date
    /// Seconds left at the time the status was taken (> 0).
    public let remaining: TimeInterval
}

public struct CoordinatorStatus {
    public let devices: [DeviceStatus]
    public let placeMode: PlaceMode
    public let routerMAC: String?
    public let warning: CoordinatorWarning?
    /// Non-nil while auto-lock is paused by a time-limited suppression.
    public let suppression: AutoLockSuppression?
}

/// Call tick, signal samples and the note*/begin* methods on the same serial execution context.
/// refreshRouterMAC may run on a background queue; only its cache is shared with tick.
/// An injected clock must support calls from both execution contexts.
///
/// Safety rules:
/// - At most one unlock attempt per lock episode (a locked period between two observed unlocks).
/// - Auto-unlock only for episodes the Coordinator caused, or that started while an absence
///   (required device away, or all group devices away) was observed. A manual or external lock
///   becomes eligible only after such an absence is seen during the episode.
/// - Lock requests are capped per unlocked period.
public final class Coordinator {
    public private(set) var warning: CoordinatorWarning?
    /// Runtime-only role override (not persisted). Same serial context as tick.
    public var ignoredDeviceIDs: Set<String> = []
    /// Called (same serial context) whenever tracker state is discarded, with a short reason
    /// such as "wake" or "manual-unlock". Diagnostics only; never carries secrets.
    public var onTrackersReset: ((String) -> Void)?
    /// Called (same serial context) when a device's connection link goes down or up. For a
    /// drop, `grace` is the extended lost timeout in seconds, or nil when the device was weak.
    /// Diagnostics only; the id is the configured device id (hash it before logging).
    public var onLinkChange: ((_ id: String, _ up: Bool, _ grace: TimeInterval?) -> Void)?

    public static let attemptCooldown: TimeInterval = 10
    public static let maxLockAttempts = 3
    public static let manualUnlockSuppression: TimeInterval = 60
    /// Time after an unlock attempt during which an observed unlock is attributed to it.
    public static let unlockAttributionWindow: TimeInterval = 15
    /// Time after an unlock attempt after which a still-locked screen raises a warning.
    public static let unlockConfirmDelay: TimeInterval = 5
    /// How long a lock request (coordinator or manual) may take to be observed.
    public static let lockOriginWindow: TimeInterval = 10
    /// How long a lock-state hint may disagree with the polled state before it is ignored.
    public static let lockHintLifetime: TimeInterval = 10
    private static let routerCacheLifetime: TimeInterval = 300
    private static let maxUnlockSkips = 3

    private enum LockOrigin { case coordinator, manual }

    private struct LockEpisode {
        var autoUnlockAllowed: Bool
        /// Started by a lock this Coordinator requested.
        var coordinatorCaused = false
        /// Started by a manual / external lock while no absence was seen.
        var manualOrigin = false
        var unlockAttemptAt: Date?
        var unlockSkips = 0
        var unlockRetryAfter: Date = .distantPast
    }

    private var settings: AppSettings
    private var source: SignalSource
    private let screen: ScreenControlling
    private let router: RouterMACProviding
    private let passwords: PasswordStore
    private let clock: () -> Date
    private let media: MediaControlling
    private let performUnlock: UnlockPerformer
    /// A tick gap longer than this (sleep, a stalled process) starts a fresh observation window.
    public var sleepGapThreshold: TimeInterval = 5
    /// How long `noteWillSleep` may suspend decisions without a following wake.
    public static let sleepSuspendLimit: TimeInterval = 60
    private var lastTickAt: Date?
    private var sleepingSince: Date?
    private var sessionActive = true
    private var sessionInactiveSince: Date?
    /// A session resign/become pair shorter than this, during which ticks kept running, is
    /// treated as a blip (no fresh window): no time passed in which samples could go stale.
    public var sessionBlipThreshold: TimeInterval = 5
    /// Set by a fresh window after sleep / session switch; the first lock episode observed
    /// right after it counts as manual unless the Coordinator caused it.
    private var wakeLockCheck = false
    /// True while an unlock typing sequence is running; no decisions are made meanwhile.
    private var unlockInFlight = false
    /// True while we sent a pause that has not been answered by a play yet.
    private var pausedByUs = false
    /// Set when an away episode has fired its media action; cleared once the devices are
    /// present again (unlock-side condition), so the action is not repeated every tick.
    private var awayHandled = false
    private var trackers: [String: DeviceTracker] = [:]
    private var suppressUntil: Date = .distantPast
    private var suppressReason: AutoLockSuppressionReason = .requested
    private var sourceWasAvailable: Bool
    private var graceStartedAt: [String: Date] = [:]

    private var episode: LockEpisode?
    private var pendingLockOrigin: (origin: LockOrigin, at: Date)?
    private var lockHint: (locked: Bool, at: Date)?
    private var lockAttempts = 0
    private var lockRetryAfter: Date = .distantPast
    /// False after a manual unlock until every device needed for "present" has been seen near.
    private var autoLockArmed = true
    /// While unlocked: true once an absence is seen, false again once presence is seen. Lets an
    /// external lock that starts right after an absence count as "began after seen away".
    private var absenceSinceLastPresent = false
    /// No lock before this time (fresh observation window after launch/wake).
    private var lockGraceUntil: Date = .distantPast

    private let routerRefreshLock = NSLock()
    private let routerCacheLock = NSLock()
    // Guarded by routerCacheLock.
    private var cachedRouterMAC: String?
    private var routerLastSuccessAt: Date?
    private var routerGeneration = 0
    private var routerFreshForWindow = true

    public init(
        settings: AppSettings,
        source: SignalSource,
        screen: ScreenControlling,
        router: RouterMACProviding,
        passwords: PasswordStore,
        clock: @escaping () -> Date = Date.init,
        media: MediaControlling = NoMediaControl(),
        performUnlock: @escaping UnlockPerformer = { work, completion in completion(work()) }
    ) {
        self.media = media
        self.performUnlock = performUnlock
        self.settings = settings
        self.source = source
        self.screen = screen
        self.router = router
        self.passwords = passwords
        self.clock = clock
        self.sourceWasAvailable = source.isAvailable

        for device in settings.devices {
            trackers[device.id] = DeviceTracker(thresholds: device.thresholds)
        }
        resetTrackers(at: clock(), reason: "launch")
        self.source.onSample = { [weak self] id, rssi, at in
            self?.trackers[id]?.ingest(rssi: rssi, at: at)
        }
        self.source.onLinkChange = { [weak self] id, up, _ in
            self?.noteLink(id: id, up: up)
        }
    }

    /// Swap settings in place. Keeps suppression, retry state, router cache and the ignored set.
    /// Trackers are kept for devices whose thresholds and tracking are unchanged; added or
    /// changed devices get fresh trackers with a new grace period. Same serial context as tick.
    public func updateSettings(_ new: AppSettings) {
        let old = Dictionary(settings.devices.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = clock()
        var kept: [String: DeviceTracker] = [:]
        var graces: [String: Date] = [:]
        for device in new.devices {
            if let prev = old[device.id], prev.thresholds == device.thresholds,
               prev.tracking == device.tracking, let tracker = trackers[device.id] {
                kept[device.id] = tracker
                graces[device.id] = graceStartedAt[device.id] ?? now
            } else {
                kept[device.id] = DeviceTracker(thresholds: device.thresholds)
                graces[device.id] = now
            }
        }
        trackers = kept
        graceStartedAt = graces
        settings = new
    }

    /// A connect-mode device's link went down (reconnect pending) or came back up.
    /// Same serial context as tick.
    public func noteLink(id: String, up: Bool) {
        guard let tracker = trackers[id] else { return }
        if up {
            onLinkChange?(id, true, nil)
        } else {
            let grace = tracker.noteLinkDown(strictOffsetDB: currentMode(at: clock()).offset)
            onLinkChange?(id, false, grace)
        }
    }

    public func suppressAutoLock(until: Date) {
        suppressAutoLock(until: until, reason: .requested)
    }

    private func suppressAutoLock(until: Date, reason: AutoLockSuppressionReason) {
        if until > suppressUntil { suppressReason = reason }
        suppressUntil = max(suppressUntil, until)
    }

    /// The user asked for a lock (e.g. 「今すぐロック」). Call right before locking the screen.
    /// The resulting lock episode is not auto-unlocked until an absence is seen and the
    /// devices are near again.
    public func noteManualLock() {
        pendingLockOrigin = (.manual, clock())
    }

    /// Authoritative lock-state hint (e.g. com.apple.screenIsLocked / screenIsUnlocked
    /// distributed notifications). Used while it disagrees with the polled state, for at most
    /// `lockHintLifetime` seconds.
    public func noteScreenLockHint(locked: Bool) {
        lockHint = (locked, clock())
    }

    /// Start a fresh observation window (launch, wake from sleep): trackers restart as unknown
    /// with a new grace period, the router cache is invalidated, no lock happens during the
    /// grace period, and no decision is made until a router refresh started after this call
    /// succeeds (or the grace period ends).
    public func beginObservationWindow() {
        beginObservationWindow(reason: "observation-window")
    }

    private func beginObservationWindow(reason: String) {
        let now = clock()
        resetTrackers(at: now, reason: reason)
        let grace = settings.devices.map(\.thresholds.lostTimeout).max() ?? 0
        lockGraceUntil = now.addingTimeInterval(grace)
        lockAttempts = 0
        lockRetryAfter = .distantPast
        routerCacheLock.lock()
        routerGeneration += 1
        routerFreshForWindow = false
        cachedRouterMAC = nil
        routerLastSuccessAt = nil
        routerCacheLock.unlock()
    }

    /// The system is going to sleep: make no decisions until wake (or a tick gap) is seen.
    public func noteWillSleep() {
        sleepingSince = clock()
    }

    /// The system woke: start a fresh observation window. A lock present now is treated as
    /// manual unless this Coordinator requested it before sleeping.
    public func noteDidWake() {
        let now = clock()
        // A wake notification without a preceding sleep notification while ticks kept running
        // (no tick gap) means no time passed in which samples could go stale: keep trackers.
        if sleepingSince == nil, let last = lastTickAt,
           now.timeIntervalSince(last) <= sleepGapThreshold {
            return
        }
        sleepingSince = nil
        beginFreshWindowAfterPause(reason: "wake")
    }

    /// Fast user switching: while this login session is not the active console session, no
    /// decisions are made. Becoming active again starts a fresh observation window.
    public func noteSessionActive(_ active: Bool) {
        guard active != sessionActive else { return }
        sessionActive = active
        let now = clock()
        if !active {
            sessionInactiveSince = now
            return
        }
        let since = sessionInactiveSince
        sessionInactiveSince = nil
        if let since, now.timeIntervalSince(since) < sessionBlipThreshold,
           let last = lastTickAt, now.timeIntervalSince(last) <= sleepGapThreshold {
            return
        }
        beginFreshWindowAfterPause(reason: "session-active")
    }

    private func beginFreshWindowAfterPause(reason: String) {
        let coordinatorLockPending = pendingLockOrigin?.origin == .coordinator
        beginObservationWindow(reason: reason)
        absenceSinceLastPresent = false
        if var current = episode, !current.coordinatorCaused {
            current.autoUnlockAllowed = false
            current.manualOrigin = true
            episode = current
        }
        if coordinatorLockPending, let pending = pendingLockOrigin {
            // Keep the coordinator's own pre-sleep lock request attributable after the gap.
            pendingLockOrigin = (pending.origin, clock())
        }
        wakeLockCheck = true
    }

    /// Blocking lookup. The host app should call off the main thread at startup, every
    /// 30 seconds, and every 3 seconds while this returns false. Never hold the cache lock
    /// while performing I/O. Returns whether the lookup produced a MAC.
    @discardableResult
    public func refreshRouterMAC() -> Bool {
        routerRefreshLock.lock()
        defer { routerRefreshLock.unlock() }
        routerCacheLock.lock()
        let generation = routerGeneration
        routerCacheLock.unlock()
        let mac = router.currentRouterMAC()
        let now = clock()
        routerCacheLock.lock()
        defer { routerCacheLock.unlock() }
        // A lookup that started before a new observation window may be stale; drop it.
        guard generation == routerGeneration else { return false }
        if let mac {
            cachedRouterMAC = mac
            routerLastSuccessAt = now
            routerFreshForWindow = true
            return true
        } else if let lastSuccess = routerLastSuccessAt,
                  now.timeIntervalSince(lastSuccess) > Self.routerCacheLifetime {
            cachedRouterMAC = nil
            routerLastSuccessAt = nil
        }
        return false
    }

    private func routerMAC(at now: Date) -> String? {
        routerCacheLock.lock()
        defer { routerCacheLock.unlock() }
        guard let lastSuccess = routerLastSuccessAt,
              now.timeIntervalSince(lastSuccess) <= Self.routerCacheLifetime else { return nil }
        return cachedRouterMAC
    }

    private func routerReady(at now: Date) -> Bool {
        routerCacheLock.lock()
        defer { routerCacheLock.unlock() }
        return routerFreshForWindow || now >= lockGraceUntil
    }

    private func resetTrackers(at now: Date, reason: String) {
        for (id, tracker) in trackers {
            tracker.reset()
            graceStartedAt[id] = now
        }
        onTrackersReset?(reason)
    }

    private func effectiveLocked(at now: Date) -> Bool {
        let polled = screen.isLocked
        guard let hint = lockHint else { return polled }
        if hint.locked == polled || now.timeIntervalSince(hint.at) > Self.lockHintLifetime {
            lockHint = nil
            return polled
        }
        return hint.locked
    }

    /// `raw` is the tracker's own view (never-seen devices stay unknown); `effective` treats a
    /// device still unknown after its grace period as away.
    private func snapshots(at now: Date, offset: Int, locked: Bool)
        -> (effective: [DeviceSnapshot], raw: [DeviceSnapshot]) {
        var effective: [DeviceSnapshot] = []
        var raw: [DeviceSnapshot] = []
        for device in settings.devices {
            guard let tracker = trackers[device.id] else { continue }
            let presence = tracker.presence(at: now, strictOffsetDB: offset, screenLocked: locked)
            var mapped = presence
            if presence == .unknown,
               now.timeIntervalSince(graceStartedAt[device.id] ?? now) >= device.thresholds.lostTimeout {
                mapped = .away
            }
            let role: Role = ignoredDeviceIDs.contains(device.id) ? .ignored : device.role
            effective.append(DeviceSnapshot(id: device.id, role: role, presence: mapped))
            raw.append(DeviceSnapshot(id: device.id, role: role, presence: presence))
        }
        return (effective, raw)
    }

    /// The condition under which an unlocked screen would be locked.
    private static func absence(_ devices: [DeviceSnapshot]) -> Bool {
        let active = devices.filter { $0.role != .ignored }
        let required = active.filter { $0.role == .required }
        let groups = active.filter { $0.role == .group }
        if required.contains(where: { $0.presence == .away }) { return true }
        return !groups.isEmpty && groups.allSatisfy { $0.presence == .away }
    }

    /// The condition under which a locked screen would be unlocked.
    private static func present(_ devices: [DeviceSnapshot]) -> Bool {
        let active = devices.filter { $0.role != .ignored }
        guard !active.isEmpty else { return false }
        let required = active.filter { $0.role == .required }
        let groups = active.filter { $0.role == .group }
        return required.allSatisfy { $0.presence == .near }
            && (groups.isEmpty || groups.contains { $0.presence == .near })
    }

    private func currentMode(at now: Date) -> (mode: PlaceMode, mac: String?, offset: Int) {
        let mac = routerMAC(at: now)
        let mode = resolveMode(routerMAC: mac, places: settings.places, defaultMode: settings.defaultMode)
        return (mode, mac, mode == .strict ? settings.strictOffsetDB : 0)
    }

    /// Read-only status for the UI. Call on the same serial context as tick.
    public func status(at now: Date? = nil) -> CoordinatorStatus {
        let now = now ?? clock()
        let (mode, mac, offset) = currentMode(at: now)
        let snaps = snapshots(at: now, offset: offset, locked: effectiveLocked(at: now)).effective
        let devices = snaps.map { snap in
            DeviceStatus(id: snap.id, role: snap.role, rssi: trackers[snap.id]?.latestRSSI, presence: snap.presence)
        }
        let left = suppressUntil.timeIntervalSince(now)
        let suppression = left > 0 ? AutoLockSuppression(reason: suppressReason, until: suppressUntil, remaining: left) : nil
        return CoordinatorStatus(devices: devices, placeMode: mode, routerMAC: mac, warning: warning, suppression: suppression)
    }

    private func clearWarning(_ cases: CoordinatorWarning...) {
        if let warning, cases.contains(warning) { self.warning = nil }
    }

    public func tick() {
        let tickAt = clock()
        let gap = lastTickAt.map { tickAt.timeIntervalSince($0) > sleepGapThreshold } ?? false
        lastTickAt = tickAt
        if gap {
            // Woke from sleep (or the process stalled): samples are stale.
            sleepingSince = nil
            beginFreshWindowAfterPause(reason: "tick-gap")
        }
        if let since = sleepingSince {
            guard tickAt.timeIntervalSince(since) > Self.sleepSuspendLimit else { return }
            sleepingSince = nil
            beginFreshWindowAfterPause(reason: "sleep-timeout")
        }
        guard sessionActive, !unlockInFlight else { return }
        guard source.isAvailable else {
            sourceWasAvailable = false
            warning = .bluetoothUnavailable
            return
        }
        clearWarning(.bluetoothUnavailable)

        let now = clock()
        if !sourceWasAvailable {
            resetTrackers(at: now, reason: "bluetooth-available")
            sourceWasAvailable = true
        }
        if let pending = pendingLockOrigin, now.timeIntervalSince(pending.at) > Self.lockOriginWindow {
            pendingLockOrigin = nil
        }

        let isLocked = effectiveLocked(at: now)
        let (placeMode, _, offset) = currentMode(at: now)
        var snaps = snapshots(at: now, offset: offset, locked: isLocked)

        // Episode end: observed unlock.
        if !isLocked, let ended = episode {
            episode = nil
            clearWarning(.unlockFailed, .unlockLeftLocked, .unlockSkipped)
            let byCoordinator = ended.unlockAttemptAt.map {
                now.timeIntervalSince($0) <= Self.unlockAttributionWindow
            } ?? false
            if !byCoordinator {
                // Manual unlock: pause, then restart observation so stale "away" state from
                // before the unlock cannot re-lock; devices must be seen near again first.
                suppressAutoLock(until: now.addingTimeInterval(Self.manualUnlockSuppression), reason: .manualUnlock)
                resetTrackers(at: now, reason: "manual-unlock")
                autoLockArmed = false
                absenceSinceLastPresent = false
                // The user handled this episode; never resume media on their behalf later.
                pausedByUs = false
                snaps = snapshots(at: now, offset: offset, locked: isLocked)
            }
        }

        // Episode start: observed lock.
        if isLocked, episode == nil {
            let allowed: Bool
            let byCoordinator = pendingLockOrigin?.origin == .coordinator
            switch pendingLockOrigin?.origin {
            case .coordinator: allowed = true
            case .manual: allowed = false
            case nil: allowed = !wakeLockCheck && (absenceSinceLastPresent || Self.absence(snaps.raw))
            }
            pendingLockOrigin = nil
            episode = LockEpisode(autoUnlockAllowed: allowed)
            episode?.coordinatorCaused = byCoordinator
            episode?.manualOrigin = !allowed
            lockAttempts = 0
            lockRetryAfter = .distantPast
            clearWarning(.lockFailed, .lockGaveUp)
        }

        if isLocked, var current = episode {
            if !current.autoUnlockAllowed && !(settings.neverUnlockManualLocks && current.manualOrigin)
                && Self.absence(snaps.raw) {
                current.autoUnlockAllowed = true
            }
            if let attemptAt = current.unlockAttemptAt,
               now.timeIntervalSince(attemptAt) >= Self.unlockConfirmDelay,
               warning != .unlockFailed {
                warning = .unlockLeftLocked
            }
            episode = current
        }

        wakeLockCheck = false

        if !isLocked {
            if Self.absence(snaps.raw) {
                absenceSinceLastPresent = true
            } else if Self.present(snaps.raw) {
                absenceSinceLastPresent = false
                autoLockArmed = true
            }
        } else {
            absenceSinceLastPresent = false
        }

        guard now >= suppressUntil, routerReady(at: now) else { return }

        let decision = decide(devices: snaps.effective, placeMode: placeMode, isLocked: isLocked)
        if decision != .lock && !isLocked {
            lockAttempts = 0
            lockRetryAfter = .distantPast
            clearWarning(.lockGaveUp)
        }
        // Away episode ends when the unlock-side condition holds, locked or not.
        // A suspended place suppresses locking/unlocking only; media actions still run there,
        // evaluated with the normal rules (lockAndPause acts as pause-only, unlockAndPlay as
        // play-only).
        let suspended = placeMode == .suspended
        let mediaMode: PlaceMode = suspended ? .normal : placeMode
        let manualBlocked = isLocked && settings.neverUnlockManualLocks && (episode?.manualOrigin ?? false)
        let presentNow = decide(devices: snaps.effective, placeMode: mediaMode, isLocked: true) == .unlock
        if presentNow {
            awayHandled = false
            if !manualBlocked, settings.nearAction == .playOnly || (suspended && settings.nearAction == .unlockAndPlay) {
                resumeMediaIfPaused()
            }
        }
        if suspended, settings.awayAction != .lock,
           decide(devices: snaps.effective, placeMode: mediaMode, isLocked: isLocked) == .lock {
            pauseForAwayEpisode(at: now)
        }

        switch decision {
        case .lock:
            switch settings.awayAction {
            case .lock:
                attemptLock(at: now)
            case .lockAndPause:
                pauseForAwayEpisode(at: now)
                attemptLock(at: now)
            case .pauseOnly:
                pauseForAwayEpisode(at: now)
            }
        case .unlock:
            switch settings.nearAction {
            case .unlock:
                attemptUnlock(at: now)
            case .unlockAndPlay:
                // Media resumes when the typing sequence reports that it was submitted.
                attemptUnlock(at: now, resumeMedia: !manualBlocked)
            case .playOnly:
                break
            }
        case .none:
            break
        }
    }

    /// Pause at most once per away episode, under the same arming/grace rules as locking.
    private func pauseForAwayEpisode(at now: Date) {
        guard !awayHandled, autoLockArmed, now >= lockGraceUntil else { return }
        awayHandled = true
        // Only when something is known to be playing: never arm a resume for media the user
        // had paused (unknown state included).
        guard media.isPlaying == true else { return }
        media.pause()
        pausedByUs = true
    }

    private func resumeMediaIfPaused() {
        guard pausedByUs else { return }
        pausedByUs = false
        media.play()
    }

    private func attemptLock(at now: Date) {
        guard autoLockArmed, now >= lockGraceUntil, now >= lockRetryAfter else { return }
        guard lockAttempts < Self.maxLockAttempts else {
            if warning != .lockFailed { warning = .lockGaveUp }
            return
        }
        lockAttempts += 1
        lockRetryAfter = now.addingTimeInterval(Self.attemptCooldown)
        pendingLockOrigin = (.coordinator, now)
        do {
            try screen.lock()
            clearWarning(.lockFailed)
        } catch {
            pendingLockOrigin = nil
            warning = .lockFailed
        }
    }

    /// Starts at most one unlock attempt per episode. The typing runs through `performUnlock`;
    /// until it completes, ticks make no decisions.
    private func attemptUnlock(at now: Date, resumeMedia: Bool = false) {
        guard var current = episode, current.autoUnlockAllowed,
              !(settings.neverUnlockManualLocks && current.manualOrigin),
              current.unlockAttemptAt == nil,
              now >= current.unlockRetryAfter else { return }
        // Provisional: an unlock observed later is attributed to this attempt.
        current.unlockAttemptAt = now
        episode = current
        unlockInFlight = true
        let screen = self.screen
        let passwords = self.passwords
        // The password read (key helper process, may take seconds) runs inside `work`, i.e. on
        // the typing queue, never on the Coordinator's queue.
        performUnlock({
            switch passwords.load() {
            case .found(let password):
                return Result { try screen.unlock(password: password) }
            case .notFound:
                return .failure(PasswordReadFailure.notFound)
            case .inaccessible:
                return .failure(PasswordReadFailure.inaccessible)
            }
        }) { [weak self] result in
            self?.finishUnlock(result, startedAt: now, resumeMedia: resumeMedia)
        }
    }

    private enum PasswordReadFailure: Error { case notFound, inaccessible }

    private func finishUnlock(_ result: Result<UnlockOutcome, Error>, startedAt now: Date, resumeMedia: Bool) {
        unlockInFlight = false
        guard var current = episode else { return }
        if case .failure(let error as PasswordReadFailure) = result {
            current.unlockAttemptAt = nil
            if error == .inaccessible {
                warning = .passwordUnavailable
                current.unlockRetryAfter = now.addingTimeInterval(Self.attemptCooldown)
            }
            episode = current
            return
        }
        clearWarning(.passwordUnavailable)
        var submitted = false
        switch result {
        case .success(.submitted):
            submitted = true
        case .success(.abandoned):
            break
        case .success(.notAttempted):
            current.unlockAttemptAt = nil
            current.unlockSkips += 1
            current.unlockRetryAfter = now.addingTimeInterval(Self.attemptCooldown)
            if current.unlockSkips >= Self.maxUnlockSkips { warning = .unlockSkipped }
        case .failure:
            warning = .unlockFailed
        }
        episode = current
        if submitted, resumeMedia { resumeMediaIfPaused() }
    }
}
