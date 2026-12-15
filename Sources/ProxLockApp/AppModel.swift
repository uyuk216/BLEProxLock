import Foundation
import AppKit
import SwiftUI
import ApplicationServices
import ServiceManagement
import ProxCore
import ProxScreen

struct DeviceRow: Identifiable, Equatable {
    let id: String
    let name: String
    let role: Role
    let rssi: Int?
    let presence: Presence
    let isIgnoredNow: Bool

    var presenceText: String {
        switch presence {
        case .near: return L("近い")
        case .away: return L("遠い")
        case .unknown: return L("見えない")
        }
    }

    var rssiText: String { rssi.map { Lf("%ld dBm", $0) } ?? "-" }

    /// Same except for RSSI moves smaller than `tolerance` dB (nil vs value always differs).
    /// A nil tolerance ignores RSSI entirely (presence-level comparison).
    func isClose(to other: DeviceRow, tolerance: Int?) -> Bool {
        guard id == other.id, name == other.name, role == other.role,
              presence == other.presence, isIgnoredNow == other.isIgnoredNow else { return false }
        guard let tolerance else { return true }
        switch (rssi, other.rssi) {
        case (nil, nil): return true
        case let (a?, b?): return abs(a - b) < tolerance
        default: return false
        }
    }
}

/// What the tick publishes to the main thread. Republished only when it meaningfully changes.
struct PublishedStatus: Equatable {
    var rows: [DeviceRow]
    var placeName: String
    var placeMode: PlaceMode
    var routerMAC: String?
    var warnings: [AppWarning]
    /// End of the auto-lock pause after a manual unlock (nil when not paused).
    var manualPauseUntil: Date? = nil

    /// RSSI jitter below this many dB does not wake the main thread (only while Settings is visible;
    /// otherwise RSSI changes are not published at all).
    static let rssiTolerance = 3

    func isClose(to other: PublishedStatus, rssiTolerance: Int? = Self.rssiTolerance) -> Bool {
        placeName == other.placeName && placeMode == other.placeMode && routerMAC == other.routerMAC
            && warnings == other.warnings && manualPauseUntil == other.manualPauseUntil && rows.count == other.rows.count
            && zip(rows, other.rows).allSatisfy { $0.isClose(to: $1, tolerance: rssiTolerance) }
    }
}

enum SettingsTab: String, Hashable, CaseIterable { case devices, places, general, manual }

/// A problem shown in the menu: what is wrong, how to fix it, and the place that fixes it.
struct AppWarning: Hashable {
    enum Fix: Hashable {
        case systemSettings(String)   // x-apple.systempreferences URL
        case appSettings(SettingsTab)
    }
    let text: String
    let fixLabel: String
    let fix: Fix?

    static let bluetooth = AppWarning(text: L("Bluetoothが使えません"), fixLabel: L("Bluetoothの設定を開く"),
                                      fix: .systemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"))
    static let accessibility = AppWarning(text: L("アクセシビリティの許可が必要です(自動解除に使います)"), fixLabel: L("アクセシビリティの設定を開く"),
                                          fix: .systemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"))
}

/// Menu bar glyph state, in priority order.
enum MenuBarState { case warning, locked, suspended, normal
    var symbol: String {
        switch self {
        case .warning: return "exclamationmark.triangle"
        case .locked: return "lock.fill"
        case .suspended: return "pause.circle"
        case .normal: return "iphone.radiowaves.left.and.right"
        }
    }
}

/// Wraps the scanner so samples hop onto the coordinator queue before reaching the coordinator.
private final class QueueHoppingSource: SignalSource {
    private let scanner: BLEScanner
    private let queue: DispatchQueue
    init(scanner: BLEScanner, queue: DispatchQueue) { self.scanner = scanner; self.queue = queue }
    var isAvailable: Bool { scanner.isAvailable }
    var onSample: ((String, Int, Date) -> Void)? {
        get { nil }
        set {
            guard let handler = newValue else { scanner.onSample = nil; return }
            let queue = self.queue
            scanner.onSample = { id, rssi, at in queue.async { handler(id, rssi, at) } }
        }
    }
    var onLinkChange: ((String, Bool, Date) -> Void)? {
        get { nil }
        set {
            guard let handler = newValue else { scanner.onLinkChange = nil; return }
            let queue = self.queue
            scanner.onLinkChange = { id, up, at in queue.async { handler(id, up, at) } }
        }
    }
}

final class AppModel: ObservableObject {
    @Published private(set) var settings: AppSettings
    @Published private(set) var rows: [DeviceRow] = []
    @Published private(set) var placeName = L("不明")
    @Published private(set) var placeMode: PlaceMode = .normal
    @Published private(set) var routerMAC: String?
    @Published private(set) var warnings: [AppWarning] = []
    /// End of the 60 s auto-lock pause after a manual unlock; nil otherwise.
    @Published private(set) var manualPauseUntil: Date?
    @Published private(set) var ignoredNow: Set<String> = []
    @Published private(set) var passwordRegistered = false
    @Published private(set) var launchAtLogin = false
    @Published private(set) var discovered: [DiscoveredDevice] = []
    @Published private(set) var launchHint: String?
    @Published var message: String?
    @Published private(set) var screenLocked = false
    @Published var settingsTab: SettingsTab = .devices
    private(set) lazy var updater = Updater(model: self)

    /// True while the screen is locked (by notification or by asking the session); covers an unlock in progress.
    var isScreenLockedNow: Bool { screenLocked || screen.isLocked }

    /// Whole seconds left (rounded up) in the pause after a manual unlock, or nil.
    func manualPauseRemaining(now: Date = Date()) -> Int? {
        guard let until = manualPauseUntil else { return nil }
        let left = until.timeIntervalSince(now)
        return left > 0 ? Int(left.rounded(.up)) : nil
    }

    var hasWarning: Bool { !warnings.isEmpty }

    /// Away = a required device is away, or every group device is away (ignored rows excluded).
    var anyAway: Bool {
        let active = rows.filter { !$0.isIgnoredNow && $0.role != .ignored }
        let required = active.filter { $0.role == .required }
        let groups = active.filter { $0.role == .group }
        return required.contains { $0.presence == .away }
            || (!groups.isEmpty && groups.allSatisfy { $0.presence == .away })
    }

    /// True when auto-lock is actually judging: devices registered, not at a suspended place,
    /// and at least one device still counted.
    var autoLockActive: Bool {
        let active = rows.filter { !$0.isIgnoredNow && $0.role != .ignored }
        return !rows.isEmpty && placeMode != .suspended && !active.isEmpty
    }

    /// Menu bar glyph: problem > screen locked > auto-lock off > auto-lock running.
    var menuBarState: MenuBarState {
        Self.menuBarState(warnings: warnings, screenLocked: screenLocked, rows: rows, placeMode: placeMode)
    }

    /// Pure form of `menuBarState`, so a Combine pipeline can compute it from the published values
    /// (`@Published` emits in willSet, before the property itself changes).
    static func menuBarState(warnings: [AppWarning], screenLocked: Bool, rows: [DeviceRow], placeMode: PlaceMode) -> MenuBarState {
        if !warnings.isEmpty { return .warning }
        if screenLocked { return .locked }
        let active = rows.filter { !$0.isIgnoredNow && $0.role != .ignored }
        if rows.isEmpty || placeMode == .suspended || active.isEmpty { return .suspended }
        return .normal
    }

    private let store = UserDefaultsSettingsStore()
    private let passwords = HelperPasswordStore()
    /// Pre-helper item (account "mac-login"). Never read (that would prompt); only checked by attributes and deleted.
    private let legacyPasswords = KeychainPasswordStore()
    /// The old item exists but the helper has none: the user must register once more after this update.
    /// Read on `queue`, written on main; guarded by `latestLock`.
    private var legacyNeedsReRegister = false
    private let screen = ScreenController()
    private let router = RouterMACProvider()
    private let scanner: BLEScanner
    private let queue = DispatchQueue(label: "local.bleproxlock.coordinator")
    /// Runs the unlock typing sequence (sleeps between keys) so the coordinator queue keeps ticking.
    private let typingQueue = DispatchQueue(label: "local.bleproxlock.typing")
    private let diagLog = DiagnosticLog(url: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/BLEProxLock.log"))
    private let routerQueue = DispatchQueue(label: "local.bleproxlock.router")
    private let discoveryQueue = DispatchQueue(label: "local.bleproxlock.discovery")
    private let coordinator: Coordinator
    private var discoveredByID: [String: (device: DiscoveredDevice, seenAt: Date)] = [:]
    private var discoveryTimer: DispatchSourceTimer?
    private var discoveryWanted = false
    private var observers: [NSObjectProtocol] = []
    private var tickTimer: DispatchSourceTimer?
    /// routerQueue only. Incremented to restart the refresh chain (launch, wake, settings edit).
    private var routerChain = 0
    /// The Settings window, captured by SettingsView. Main thread only.
    weak var settingsWindow: NSWindow? {
        didSet { if settingsWindow !== oldValue { updateSettingsVisibility() } }
    }
    /// queue only. While false, rows are republished only on presence-level changes.
    private var settingsVisibleOnQueue = false
    /// Last status computed by the tick, readable from any thread (guarded by `latestLock`).
    private var latestStatus: PublishedStatus?
    private let latestLock = NSLock()

    init() {
        let loaded = store.load()
        settings = loaded
        queueSettings = loaded
        scanner = BLEScanner(devices: loaded.devices)
        let coordinatorQueue = queue, typingQueue = typingQueue
        coordinator = Coordinator(settings: loaded, source: QueueHoppingSource(scanner: scanner, queue: queue), screen: screen, router: router, passwords: passwords, media: MediaController(),
                                  performUnlock: { work, completion in
                                      typingQueue.async {
                                          let result = work()
                                          coordinatorQueue.async { completion(result) }
                                      }
                                  })
        if store.lastLoadFailed {
            message = L("設定を読み込めませんでした。元のデータは保存したまま、初期設定で動いています(設定を変更すると上書きされます)")
        }
        // Attributes-only check: never loads the password or shows a Keychain prompt.
        passwordRegistered = passwords.isRegistered
        // Attributes-only (no prompt). The old item is never read automatically.
        legacyNeedsReRegister = !passwordRegistered && legacyPasswords.isRegistered
        screenLocked = screen.isLocked
        refreshLaunchAtLogin()
        // Launch is a fresh observation window: no lock during grace, router refreshed first.
        queue.sync { [coordinator] in
            coordinator.onTrackersReset = { [weak self] reason in self?.diag("trackers reset: \(reason)") }
            coordinator.onLinkChange = { [weak self] id, up, grace in
                let tag = DiagnosticLog.shortHash(id)
                if up {
                    self?.diag("\(tag) link up")
                } else if let grace {
                    self?.diag("\(tag) link down (grace \(Int(grace))s)")
                } else {
                    self?.diag("\(tag) link down (no grace, weak)")
                }
            }
            coordinator.beginObservationWindow()
        }
        startTimers()
        scheduleAccessibilityRecheckAfterBoot()
        // Developer hook for scripts/screenshots.sh: open Settings on a tab at launch.
        if let name = ProcessInfo.processInfo.environment["BLEPROXLOCK_SCREENSHOT_TAB"] {
            let tab: SettingsTab? = ["devices": .devices, "places": .places, "general": .general, "manual": .manual][name]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.openSettings(tab: tab) }
        }
        // BLEPROXLOCK_WINDOW_SIZE is ignored: the Settings window has a fixed size per tab now.
        // Developer hook for scripts/screenshots.sh: force light or dark appearance (UI only).
        if let name = ProcessInfo.processInfo.environment["BLEPROXLOCK_APPEARANCE"],
           let appearance = ["light": NSAppearance.Name.aqua, "dark": .darkAqua][name] {
            DispatchQueue.main.async { NSApp.appearance = NSAppearance(named: appearance) }
        }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let window = note.object as? NSWindow, window === self.settingsWindow else { return }
            self.discoveryWanted = false
            self.stopDiscovery()
            self.setSettingsVisible(false)
        })
        observers.append(nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let window = note.object as? NSWindow, window === self.settingsWindow else { return }
            self.updateSettingsVisibility()
        })
        observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.stopDiscovery()
        })
        observers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            if self?.discoveryWanted == true { self?.beginScanning() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                self.coordinator.noteDidWake()
                self.kickRouterRefresh()
            }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.coordinator.noteWillSleep() }
        })
        // Fast user switching: no decisions while another user's session is on the console.
        for (name, active) in [(NSWorkspace.sessionDidResignActiveNotification, false),
                               (NSWorkspace.sessionDidBecomeActiveNotification, true)] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.queue.async {
                    self.coordinator.noteSessionActive(active)
                    if active { self.kickRouterRefresh() }
                }
            })
        }
        let dnc = DistributedNotificationCenter.default()
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            observers.append(dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.screenLocked = locked
                self.queue.async { self.coordinator.noteScreenLockHint(locked: locked) }
            })
        }
    }

    private func startTimers() {
        let tick = DispatchSource.makeTimerSource(queue: queue)
        tick.schedule(deadline: .now() + 0.25, repeating: 0.25)
        tick.setEventHandler { [weak self] in self?.onTick() }
        tick.resume()
        tickTimer = tick

        kickRouterRefresh()
    }

    /// Refresh now, then every 30 s; every 3 s while the lookup returns nil.
    private func kickRouterRefresh() {
        routerQueue.async { [weak self] in
            guard let self else { return }
            self.routerChain += 1
            self.runRouterRefresh(chain: self.routerChain)
        }
    }

    // Runs on routerQueue.
    private func runRouterRefresh(chain: Int) {
        guard chain == routerChain else { return }
        let ok = coordinator.refreshRouterMAC()
        if !ok { diag("router lookup failed: \(DiagnosticLog.redactNetwork(router.lastDiagnostic))") }
        routerQueue.asyncAfter(deadline: .now() + (ok ? 30 : 3)) { [weak self] in
            self?.runRouterRefresh(chain: chain)
        }
    }

    private var lastLogged = ""
    /// queue only. Last status sent to the main thread.
    private var lastPublished: PublishedStatus?
    /// Diagnostics to ~/Library/Logs/BLEProxLock.log, only when defaults key `DiagnosticLogging` is true.
    /// Never pass secrets; device names/ids, IPs and MACs must be hashed (DiagnosticLog helpers).
    /// The file is 0600 and capped at 1 MB with one rotation.
    private func diag(_ text: String) {
        guard UserDefaults.standard.bool(forKey: "DiagnosticLogging") else { return }
        diagLog.append("\(Date()) \(text)\n")
    }

    // Runs on `queue`.
    private func onTick() {
        coordinator.tick()
        let status = coordinator.status()
        let names = Dictionary(settings0().devices.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let rows = status.devices.map {
            DeviceRow(id: $0.id, name: names[$0.id] ?? $0.id, role: configuredRole($0.id) ?? $0.role,
                      rssi: $0.rssi, presence: $0.presence, isIgnoredNow: coordinator.ignoredDeviceIDs.contains($0.id))
        }
        let place = settings0().places.first { p in
            p.routerMACs.contains { normalizeMAC($0) == status.routerMAC }
        }
        var warns: [AppWarning] = []
        if !scanner.isAvailable { warns.append(.bluetooth) }
        if !AXIsProcessTrusted() { warns.append(.accessibility) }
        switch status.warning {
        case .lockFailed:
            warns.append(AppWarning(text: L("画面をロックできませんでした"), fixLabel: L("Control+Command+Q で手動でロックしてください"), fix: nil))
        case .lockGaveUp:
            warns.append(AppWarning(text: L("ロックできず、再試行を止めました"), fixLabel: L("Control+Command+Q で手動でロックしてください"), fix: nil))
        case .unlockFailed:
            warns.append(AppWarning(text: L("自動解除に失敗しました(このロック中は再試行しません)"), fixLabel: L("パスワードを確認…"), fix: .appSettings(.general)))
        case .unlockLeftLocked:
            warns.append(AppWarning(text: L("自動解除後もロックされたままです"), fixLabel: L("パスワードを登録し直す…"), fix: .appSettings(.general)))
        case .unlockSkipped:
            warns.append(AppWarning(text: L("ロック画面を確認できず、自動解除を見送りました"), fixLabel: L("パスワードで解除してください"), fix: nil))
        case .passwordUnavailable:
            warns.append(AppWarning(text: L("保存したパスワードを読めません。設定でもう一度登録してください"), fixLabel: L("パスワードを登録し直す…"), fix: .appSettings(.general)))
        case .bluetoothUnavailable, nil: break
        }
        latestLock.lock(); let legacyOnly = legacyNeedsReRegister; latestLock.unlock()
        if legacyOnly && status.warning != .passwordUnavailable {
            // Updated from a version that stored the password directly; the helper's item is new.
            warns.append(AppWarning(text: L("保存したパスワードを読めません。設定でもう一度登録してください"), fixLabel: L("パスワードを登録し直す…"), fix: .appSettings(.general)))
        }
        if UserDefaults.standard.bool(forKey: "DiagnosticLogging") {
            let sig = "locked=\(screen.isLocked) mode=\(status.placeMode) ax=\(AXIsProcessTrusted()) warn=\(String(describing: status.warning)) " + rows.map { "\(DiagnosticLog.shortHash($0.id)):\($0.presence)/\($0.rssi.map(String.init) ?? "-")" }.joined(separator: ",")
            let coarse = sig.replacingOccurrences(of: #"/-?\d+"#, with: "", options: .regularExpression)
            if coarse != lastLogged { lastLogged = coarse; diag(sig) }
        }
        let next = PublishedStatus(rows: rows,
                                   placeName: place?.name ?? (status.routerMAC == nil ? L("不明") : L("未登録の場所")),
                                   placeMode: status.placeMode, routerMAC: status.routerMAC, warnings: warns,
                                   manualPauseUntil: status.suppression?.reason == .manualUnlock ? status.suppression?.until : nil)
        latestLock.lock(); latestStatus = next; latestLock.unlock()
        // RSSI only matters while Settings shows it; otherwise publish presence-level changes only.
        let tolerance: Int? = settingsVisibleOnQueue ? PublishedStatus.rssiTolerance : nil
        if let last = lastPublished, next.isClose(to: last, rssiTolerance: tolerance) { return }
        lastPublished = next
        DispatchQueue.main.async { self.publish(next) }
    }

    // Main thread. Assigns only the properties that changed, so unchanged ones do not emit.
    private func publish(_ next: PublishedStatus) {
        if rows != next.rows { rows = next.rows }
        if placeName != next.placeName { placeName = next.placeName }
        if placeMode != next.placeMode { placeMode = next.placeMode }
        if routerMAC != next.routerMAC { routerMAC = next.routerMAC }
        if warnings != next.warnings { warnings = next.warnings }
        if manualPauseUntil != next.manualPauseUntil { manualPauseUntil = next.manualPauseUntil }
    }

    /// Main thread. Brings the published properties up to the latest tick (fresh RSSI included),
    /// for the status menu right before it is built. Reads a lock-guarded copy instead of
    /// `queue.sync`, because the coordinator queue may itself wait on the main thread while unlocking.
    func refreshFromLatestStatus() {
        latestLock.lock(); let latest = latestStatus; latestLock.unlock()
        if let latest { publish(latest) }
    }

    // Main thread.
    private func updateSettingsVisibility() {
        guard let window = settingsWindow else { setSettingsVisible(false); return }
        setSettingsVisible(window.isVisible && window.occlusionState.contains(.visible))
    }

    private func setSettingsVisible(_ visible: Bool) {
        queue.async { [weak self] in
            guard let self, self.settingsVisibleOnQueue != visible else { return }
            self.settingsVisibleOnQueue = visible
            // Becoming visible: republish on the next tick so Settings shows current RSSI.
            if visible { self.lastPublished = nil }
        }
    }

    // Queue-side snapshot of settings (only mutated through `apply`, which hops to the queue).
    private var queueSettings: AppSettings
    private func settings0() -> AppSettings { queueSettings }
    private func configuredRole(_ id: String) -> Role? { queueSettings.devices.first { $0.id == id }?.role }

    // MARK: - Settings

    func update(_ change: (inout AppSettings) -> Void) {
        var s = settings
        change(&s)
        settings = s
        store.save(s)
        scanner.update(devices: s.devices)
        let ignored = ignoredNow
        queue.async { [self] in
            queueSettings = s
            coordinator.ignoredDeviceIDs = ignored
            coordinator.updateSettings(s)
            // updateSettings drops the router cache; refresh now instead of waiting up to 30 s.
            kickRouterRefresh()
        }
    }

    func toggleIgnoreNow(_ id: String) {
        if ignoredNow.contains(id) { ignoredNow.remove(id) } else { ignoredNow.insert(id) }
        let ignored = ignoredNow
        queue.async { [self] in coordinator.ignoredDeviceIDs = ignored }
    }

    /// Brings the Settings window forward, optionally on a given tab.
    func openSettings(tab: SettingsTab? = nil) {
        if let tab { settingsTab = tab }
        NSApp.activate(ignoringOtherApps: true)
        // Our own window instead of the SwiftUI Settings scene: the private showSettingsWindow:
        // action did nothing in release builds made with other SDKs (no app menu in this agent app).
        if ownedSettingsWindow == nil {
            // Toolbar-style tabs (NSTabViewController) like a native macOS Settings window.
            let window = NSWindow(contentViewController: SettingsTabViewController(model: self))
            // Like a native preferences window: fixed size per tab, no zoom, no full screen.
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.toolbarStyle = .preference
            window.collectionBehavior = [.fullScreenNone]
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            window.isReleasedWhenClosed = false
            // Open on the main display (the one with the menu bar), centered there.
            if let screen = NSScreen.screens.first {
                let f = screen.visibleFrame, size = window.frame.size
                window.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.midY - size.height / 2))
            } else {
                window.center()
            }
            ownedSettingsWindow = window
            settingsWindow = window
        }
        ownedSettingsWindow?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in self?.ownedSettingsWindow?.makeFirstResponder(nil) }
    }
    private var ownedSettingsWindow: NSWindow?

    /// Measured: launched as a login item right after boot, AXIsProcessTrusted() stayed false for the
    /// whole life of the process although Accessibility was granted; a fresh process saw true.
/// Bluetooth was likewise reported unavailable until the relaunch.
    /// So relaunch once per boot if trust is still missing shortly after startup.
    private func scheduleAccessibilityRecheckAfterBoot() {
        guard ProcessInfo.processInfo.systemUptime < 600 else { return }
        let bootTime = Date().addingTimeInterval(-ProcessInfo.processInfo.systemUptime)
        let key = "AXRelaunchBootTime"
        if let done = UserDefaults.standard.object(forKey: key) as? Date, abs(done.timeIntervalSince(bootTime)) < 60 { return }
        // Bluetooth showed the same pattern (unavailable for 30 min after boot until a relaunch).
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            guard let self, !AXIsProcessTrusted() || !self.scanner.isAvailable else { return }
            UserDefaults.standard.set(bootTime, forKey: key)
            relaunchApp()
        }
    }

    /// Carries out a warning's fix (opens System Settings or a Settings tab).
    func perform(_ fix: AppWarning.Fix) {
        switch fix {
        case .systemSettings(let s): if let url = URL(string: s) { NSWorkspace.shared.open(url) }
        case .appSettings(let tab): openSettings(tab: tab)
        }
    }

    func lockNow() {
        queue.async { [self] in
            // A manual lock must not be auto-undone by the Coordinator.
            coordinator.noteManualLock()
            do { try screen.lock() } catch { DispatchQueue.main.async { self.message = L("画面をロックできませんでした。Control+Command+Q で手動でロックしてください。") } }
        }
    }

    func registerCurrentPlace(name: String) {
        guard let mac = routerMAC.flatMap(normalizeMAC) else { message = L("接続中のルーターを確認できないため、場所を登録できません。Wi-Fi などのネットワークにつないでから、もう一度押してください。"); return }
        if let existing = settings.places.first(where: { $0.routerMACs.contains { normalizeMAC($0) == mac } }) {
            message = Lf("このルーターは「%@」として登録済みです。名前や動作は一覧から変えてください", existing.name)
            return
        }
        update { $0.places.append(PlaceProfile(name: name, routerMACs: [mac], mode: .normal)) }
    }

    // MARK: - Discovery

    func startDiscovery() {
        discoveryWanted = true
        beginScanning()
    }

    private func beginScanning() {
        discoveryQueue.async { [self] in
            discoveredByID = [:]
            discoveryTimer?.cancel()
            let t = DispatchSource.makeTimerSource(queue: discoveryQueue)
            t.schedule(deadline: .now() + 1, repeating: 1)
            t.setEventHandler { [weak self] in self?.publishDiscovered() }
            t.resume()
            discoveryTimer = t
        }
        DispatchQueue.main.async { self.discovered = [] }
        scanner.startDiscovery { [weak self] device in
            guard let self else { return }
            self.discoveryQueue.async { self.discoveredByID[device.id] = (device, Date()) }
        }
    }

    // Runs on discoveryQueue, at most once per second.
    private func publishDiscovered() {
        let cutoff = Date().addingTimeInterval(-15)
        discoveredByID = discoveredByID.filter { $0.value.seenAt >= cutoff }
        let list = discoveredByID.values.map { $0.device }.sorted { $0.rssi > $1.rssi }
        DispatchQueue.main.async { self.discovered = list }
    }

    func stopDiscovery() {
        scanner.stopDiscovery()
        discoveryQueue.async { [self] in
            discoveryTimer?.cancel()
            discoveryTimer = nil
        }
    }

    func addDevice(_ d: DiscoveredDevice) {
        guard !settings.devices.contains(where: { $0.id == d.id }) else { return }
        let cfg = DeviceConfig(id: d.id, name: d.name ?? L("名前なし"), role: .required,
                               tracking: .connect, thresholds: DeviceThresholds())
        update { $0.devices.append(cfg) }
    }

    // MARK: - General

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { message = L("ログイン時の起動を変更できませんでした。アプリを /Applications に移動してから試すか、システム設定の「一般」→「ログイン項目」で変更してください。") }
        refreshLaunchAtLogin()
    }

    private func refreshLaunchAtLogin() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        launchHint = status == .requiresApproval ? L("システム設定の「ログイン項目」で許可してください") : nil
    }

    func savePassword(_ p: String) {
        guard !p.isEmpty else { return }
        do {
            try passwords.write(p); passwordRegistered = passwords.isRegistered
            if passwordRegistered { setLegacyNeedsReRegister(false) }
        } catch { message = L("パスワードをキーチェーンに保存できませんでした。もう一度「登録」を押してください。続く場合はキーチェーンアクセスでログインキーチェーンを確認してください。") }
    }

    func clearPassword() {
        do {
            try passwords.clear()
            // Also remove the pre-helper item (this may show a Keychain prompt; explicit user action only).
            if legacyPasswords.isRegistered { try legacyPasswords.clear() }
            setLegacyNeedsReRegister(false)
            passwordRegistered = passwords.isRegistered
        } catch { message = L("パスワードをキーチェーンから削除できませんでした。もう一度「削除」を押してください。") }
    }

    private func setLegacyNeedsReRegister(_ v: Bool) {
        latestLock.lock(); legacyNeedsReRegister = v; latestLock.unlock()
    }
}
