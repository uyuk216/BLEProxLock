import CoreBluetooth
import Foundation

/// CoreBluetooth uses 127 for an unavailable reading; zero is not a sample.
public func isValidRSSI(_ value: Int) -> Bool {
    (-127 ... -1).contains(value)
}

public struct ReconnectBackoff {
    private var delay: TimeInterval = 1

    public init() {}

    public mutating func nextDelay() -> TimeInterval {
        let result = delay
        delay = min(delay * 2, 30)
        return result
    }

    public mutating func reset() { delay = 1 }
}

/// Reconnect timing for one connect-mode device. A peer-initiated drop of a link that
/// stayed up for `healthyDuration` reconnects immediately for the next few attempts;
/// repeated connect failures (and links that drop right after connecting) keep the
/// exponential backoff so a misbehaving peer cannot cause a tight loop.
struct ReconnectPolicy {
    static let immediateAttemptsAfterHealthyDrop = 3
    static let healthyDuration: TimeInterval = 5

    private var backoff = ReconnectBackoff()
    private var immediateLeft = 0

    mutating func noteConnected() {
        backoff.reset()
        immediateLeft = 0
    }

    /// `connectedFor`: how long the link was up before the peer dropped it.
    mutating func notePeerDisconnect(connectedFor: TimeInterval) {
        guard connectedFor >= Self.healthyDuration else { return }
        backoff.reset()
        immediateLeft = Self.immediateAttemptsAfterHealthyDrop
    }

    mutating func nextDelay() -> TimeInterval {
        if immediateLeft > 0 {
            immediateLeft -= 1
            return 0
        }
        return backoff.nextDelay()
    }
}

/// Where an RSSI reading came from. Internal only: the Coordinator sees one stream.
enum SampleSource { case connection, advertisement }

enum SampleRouting {
    /// Connect-mode devices use advertisement RSSI only while the GATT link is down, so a
    /// dropped link does not starve the tracker, and never both sources at once (which
    /// would double-count jitter).
    static func accepts(tracking: TrackingMode, source: SampleSource, connected: Bool) -> Bool {
        switch (tracking, source) {
        case (.advertise, .advertisement): return true
        case (.advertise, .connection): return false
        case (.connect, .connection): return connected
        case (.connect, .advertisement): return !connected
        }
    }
}

/// Pure lifecycle decisions, including acknowledgements that arrive after the
/// bounded cancellation fence. CoreBluetooth terminal callbacks carry no token.
struct ConnectionAttempt {
    enum End: Equatable { case ended, cancellationAcknowledged, ignored }
    enum EndEvent {
        case callback
        case cancel(token: UUID?)
        case disconnected(token: UUID)

        var requestsCancellation: Bool {
            if case .cancel = self { return true }
            return false
        }
    }
    private(set) var token: UUID?
    private(set) var cancellationToken: UUID?
    private var lateAcknowledgements = 0
    var awaitingCancellation: Bool { cancellationToken != nil }

    mutating func begin() -> UUID? {
        guard token == nil, !awaitingCancellation else { return nil }
        let next = UUID()
        token = next
        return next
    }

    mutating func releaseCancellation(token expected: UUID) -> End {
        guard cancellationToken == expected else { return .ignored }
        cancellationToken = nil
        lateAcknowledgements += 1
        return .cancellationAcknowledged
    }

    mutating func end(_ event: EndEvent) -> End {
        switch event {
        case .callback:
            // Only real CoreBluetooth callbacks consume late acknowledgements.
            if lateAcknowledgements > 0 {
                lateAcknowledgements -= 1
                return .ignored
            }
            if awaitingCancellation {
                cancellationToken = nil
                return .cancellationAcknowledged
            }
            guard token != nil else { return .ignored }
            token = nil
        case .cancel(let expected):
            // Removal can find a live peripheral without an active attempt.
            // Give that cancel its own fence, but never cancel twice or let a
            // stale request (including nil) end a newer attempt.
            guard expected == token, !awaitingCancellation else { return .ignored }
            cancellationToken = token ?? UUID()
            token = nil
        case .disconnected(let expected):
            guard expected == token else { return .ignored }
            token = nil
        }
        return .ended
    }
}

enum BLEScannerTiming {
    static let connectWatchdog: TimeInterval = 30
    static let cancellationFenceRelease: TimeInterval = 5
}

public struct DiscoveredDevice {
    public let id: String
    public let name: String?
    public let rssi: Int
    public let isApple: Bool
}

/// The host must retain this scanner (CoreBluetooth delegates are weak), provide
/// Bluetooth usage-description/signing permissions, and marshal samples onto the
/// Coordinator's serial execution context before ingesting them.
public final class BLEScanner: NSObject, SignalSource {
    private let queue = DispatchQueue(label: "BLEProxLock.BLEScanner")
    private let queueKey = DispatchSpecificKey<Void>()
    private let lock = NSLock()
    private var available = false
    private var sampleHandler: ((String, Int, Date) -> Void)?
    private var linkHandler: ((String, Bool, Date) -> Void)?
    private let clock: () -> Date
    private var central: CBCentralManager!

    // Accessed exclusively on queue after initialization. Keys are parsed UUIDs,
    // but samples preserve the exact configured String used by Coordinator.
    private var devices: [UUID: DeviceConfig] = [:]
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var attempts: [UUID: ConnectionAttempt] = [:]
    private var connecting: Set<UUID> = []
    private var retrievedIdentifiers: Set<UUID> = []
    private var consecutiveConnectionFailures: [UUID: Int] = [:]
    private var connected: Set<UUID> = []
    private var cancelling: Set<UUID> = []
    private var backoffs: [UUID: ReconnectPolicy] = [:]
    private var connectedSince: [UUID: Date] = [:]
    private var retries: [UUID: (token: UUID, work: DispatchWorkItem, ready: Bool)] = [:]
    private var connectWatchdogs: [UUID: DispatchWorkItem] = [:]
    private var cancellationFallbacks: [UUID: DispatchWorkItem] = [:]
    private var readTimer: DispatchSourceTimer?
    private var discoveryHandler: ((DiscoveredDevice) -> Void)?

    public var isAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return available
    }

    public var onSample: ((String, Int, Date) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return sampleHandler
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            sampleHandler = newValue
        }
    }

    public var onLinkChange: ((String, Bool, Date) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return linkHandler
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            linkHandler = newValue
        }
    }

    public init(devices: [DeviceConfig], clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        super.init()
        queue.setSpecific(key: queueKey, value: ())
        // Initialize on the delegate queue so no callback can race assignment.
        queue.sync {
            self.devices = Self.index(devices)
            central = CBCentralManager(delegate: self, queue: queue,
                                      options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }

    deinit {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            tearDown()
        } else {
            queue.sync { tearDown() }
        }
    }

    /// Invalid UUIDs are ignored; for duplicate UUIDs the last entry wins.
    public func update(devices: [DeviceConfig]) {
        queue.async { [weak self] in
            guard let self else { return }
            self.devices = Self.index(devices)
            for id in Array(self.retries.keys) where self.devices[id]?.tracking != .connect {
                self.retries.removeValue(forKey: id)?.work.cancel()
            }
            for id in Array(self.connectWatchdogs.keys) where self.devices[id]?.tracking != .connect {
                self.connectWatchdogs.removeValue(forKey: id)?.cancel()
            }
            self.backoffs = self.backoffs.filter { self.devices[$0.key]?.tracking == .connect }
            for (id, peripheral) in Array(self.peripherals) where self.devices[id]?.tracking != .connect {
                let inFlight = self.connecting.contains(id) || self.connected.contains(id)
                    || self.cancelling.contains(id) || peripheral.state != .disconnected
                self.connected.remove(id)
                self.connectedSince.removeValue(forKey: id)
                self.connecting.remove(id)
                self.connectWatchdogs.removeValue(forKey: id)?.cancel()
                self.retrievedIdentifiers.remove(id)
                self.consecutiveConnectionFailures.removeValue(forKey: id)
                if !inFlight {
                    // A failed connection waiting for backoff is already idle;
                    // cancelling it would not necessarily deliver a callback.
                    peripheral.delegate = nil
                    self.peripherals.removeValue(forKey: id)
                    self.cancellationFallbacks.removeValue(forKey: id)?.cancel()
                    // Keep late-acknowledgement history across removal/re-addition.
                    continue
                }
                // Use the same tokened fence/fallback as watchdog cancellation.
                if !self.cancelling.contains(id) {
                    self.connectionEnded(peripheral, event: .cancel(token: self.attempts[id]?.token))
                }
            }
            self.resumeTracking()
        }
    }

    /// Reports valid advertisements on the scanner queue; names are returned to
    /// this explicit UI callback only and are never logged by the scanner.
    public func startDiscovery(_ handler: @escaping (DiscoveredDevice) -> Void) {
        queue.async { [weak self] in
            self?.discoveryHandler = handler
            self?.refreshScan()
        }
    }

    /// Asynchronous: advertisements queued before this operation may still arrive.
    public func stopDiscovery() {
        queue.async { [weak self] in
            self?.discoveryHandler = nil
            self?.refreshScan()
        }
    }

    private static func index(_ configs: [DeviceConfig]) -> [UUID: DeviceConfig] {
        var result: [UUID: DeviceConfig] = [:]
        for config in configs {
            if let id = UUID(uuidString: config.id) { result[id] = config }
        }
        return result
    }

    private var canUseBluetooth: Bool {
        central.state == .poweredOn && CBManager.authorization == .allowedAlways
    }

    private func resumeTracking() {
        guard canUseBluetooth else { return }
        for (id, config) in devices where config.tracking == .connect {
            attemptConnection(id)
        }
        refreshReadTimer()
        refreshScan()
    }

    private func attemptConnection(_ id: UUID) {
        guard canUseBluetooth, devices[id]?.tracking == .connect,
              !connecting.contains(id), !connected.contains(id),
              !cancelling.contains(id), retries[id] == nil else { return }
        let peripheral: CBPeripheral
        if let existing = peripherals[id] {
            peripheral = existing
        } else if let retrieved = central.retrievePeripherals(withIdentifiers: [id]).first {
            peripheral = retrieved
            retrievedIdentifiers.insert(id)
        } else {
            return // Scan until this Mac learns the UUID.
        }
        peripherals[id] = peripheral
        peripheral.delegate = self
        guard let token = attempts[id, default: ConnectionAttempt()].begin() else { return }
        connecting.insert(id)
        central.connect(peripheral, options: nil)
        let watchdog = DispatchWorkItem { [weak self, weak peripheral] in
            guard let self, let peripheral, self.connecting.contains(id),
                  self.peripherals[id] === peripheral else { return }
            self.connectionEnded(peripheral, event: .cancel(token: token))
        }
        connectWatchdogs[id] = watchdog
        queue.asyncAfter(deadline: .now() + BLEScannerTiming.connectWatchdog, execute: watchdog)
    }

    private func refreshScan() {
        guard canUseBluetooth else { return }
        // Connect-mode devices are scanned for whenever their link is down: to learn the
        // UUID, and to keep presence fed from advertisements while reconnecting.
        let needed = discoveryHandler != nil || devices.contains { id, config in
            config.tracking == .advertise || !connected.contains(id)
        }
        if needed && !central.isScanning {
            central.scanForPeripherals(withServices: nil,
                                      options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        } else if !needed && central.isScanning {
            central.stopScan()
        }
    }

    private func refreshReadTimer() {
        guard canUseBluetooth, !connected.isEmpty else {
            readTimer?.cancel()
            readTimer = nil
            return
        }
        guard readTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)  // 4 Hz keeps unlock latency low
        timer.setEventHandler { [weak self] in
            guard let self, self.canUseBluetooth else { return }
            for id in Array(self.connected) where self.devices[id]?.tracking == .connect {
                guard let peripheral = self.peripherals[id] else { continue }
                if peripheral.state == .disconnected {
                    // A tokenless terminal event may have consumed an old ack
                    // slot. Reconcile actual disconnected state on the next tick
                    // so a genuine new disconnect cannot leave polling stuck.
                    if let token = self.attempts[id]?.token {
                        self.connectionEnded(peripheral, event: .disconnected(token: token))
                    }
                } else {
                    peripheral.readRSSI()
                }
            }
        }
        readTimer = timer
        timer.resume()
    }

    private func scheduleReconnect(_ id: UUID) {
        guard canUseBluetooth, devices[id]?.tracking == .connect, retries[id] == nil else { return }
        var backoff = backoffs[id] ?? ReconnectPolicy()
        let delay = backoff.nextDelay()
        backoffs[id] = backoff
        let token = UUID()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.retries[id]?.token == token else { return }
            if self.cancelling.contains(id) {
                self.retries[id]?.ready = true
                return
            }
            self.retries.removeValue(forKey: id)
            self.attemptConnection(id)
            self.refreshScan()
        }
        retries[id] = (token, work, false)
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func emit(id: String, rssi: Int) {
        guard canUseBluetooth, isValidRSSI(rssi) else { return }
        // Copy under the lock, invoke outside it so callbacks can set onSample.
        let handler = onSample
        handler?(id, rssi, clock())
    }

    private func emitLink(_ id: UUID, up: Bool) {
        guard let config = devices[id], config.tracking == .connect else { return }
        let handler = onLinkChange
        handler?(config.id, up, clock())
    }

    private func stopTracking() {
        readTimer?.cancel()
        readTimer = nil
        for retry in retries.values { retry.work.cancel() }
        retries.removeAll()
        for watchdog in connectWatchdogs.values { watchdog.cancel() }
        connectWatchdogs.removeAll()
        for fallback in cancellationFallbacks.values { fallback.cancel() }
        cancellationFallbacks.removeAll()
        retrievedIdentifiers.removeAll()
        for peripheral in peripherals.values {
            peripheral.delegate = nil
            if central.state == .poweredOn {
                central.cancelPeripheralConnection(peripheral)
            }
        }
        peripherals.removeAll()
        connecting.removeAll()
        connected.removeAll()
        connectedSince.removeAll()
        cancelling.removeAll()
        attempts.removeAll()
        // Preserve backoff until a successful connection (including power cycles).
    }

    private func tearDown() {
        if central.isScanning { central.stopScan() }
        central.delegate = nil
        stopTracking()
    }
}

extension BLEScanner: CBCentralManagerDelegate, CBPeripheralDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let usable = canUseBluetooth
        lock.lock()
        available = usable
        lock.unlock()
        if usable {
            resumeTracking()
        } else {
            // CoreBluetooth ends scans/connections itself when powered off;
            // avoid issuing connection commands in an invalid manager state.
            if central.isScanning { central.stopScan() }
            stopTracking()
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard canUseBluetooth else { return }
        let id = peripheral.identifier
        if devices[id]?.tracking == .connect, peripherals[id] == nil {
            peripherals[id] = peripheral
            attemptConnection(id)
            refreshScan()
        }
        let value = RSSI.intValue
        guard isValidRSSI(value) else { return }
        if let config = devices[id],
           SampleRouting.accepts(tracking: config.tracking, source: .advertisement,
                                 connected: connected.contains(id)) {
            emit(id: config.id, rssi: value)
        }
        if let handler = discoveryHandler {
            let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
            let bytes = data.map { Array($0.prefix(2)) } ?? []
            let apple = bytes.count == 2 && bytes[0] == 0x4C && bytes[1] == 0x00
            handler(DiscoveredDevice(id: id.uuidString,
                                     name: advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name,
                                     rssi: value, isApple: apple))
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let id = peripheral.identifier
        guard peripherals[id] === peripheral else { return }
        guard canUseBluetooth, devices[id]?.tracking == .connect,
              !cancelling.contains(id), attempts[id]?.token != nil else {
            if canUseBluetooth { central.cancelPeripheralConnection(peripheral) }
            return
        }
        connectWatchdogs.removeValue(forKey: id)?.cancel()
        connecting.remove(id)
        connected.insert(id)
        consecutiveConnectionFailures.removeValue(forKey: id)
        retrievedIdentifiers.remove(id)
        backoffs[id, default: ReconnectPolicy()].noteConnected()
        connectedSince[id] = clock()
        retries.removeValue(forKey: id)?.work.cancel()
        peripheral.delegate = self
        emitLink(id, up: true)
        peripheral.readRSSI()
        refreshReadTimer()
        refreshScan()
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                               error: Error?) {
        connectionEnded(peripheral, event: .callback)
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                               error: Error?) {
        connectionEnded(peripheral, event: .callback)
    }

    private func connectionEnded(_ peripheral: CBPeripheral, event: ConnectionAttempt.EndEvent) {
        let id = peripheral.identifier
        guard peripherals[id] === peripheral else { return }
        let outcome = attempts[id, default: ConnectionAttempt()].end(event)
        finishConnectionEnd(peripheral, outcome: outcome, cancel: event.requestsCancellation)
    }

    private func startCancellationFallback(_ peripheral: CBPeripheral, token: UUID) {
        let id = peripheral.identifier
        cancellationFallbacks.removeValue(forKey: id)?.cancel()
        let work = DispatchWorkItem { [weak self, weak peripheral] in
            guard let self, let peripheral, self.peripherals[id] === peripheral else { return }
            let outcome = self.attempts[id]?.releaseCancellation(token: token) ?? .ignored
            self.finishConnectionEnd(peripheral, outcome: outcome)
        }
        cancellationFallbacks[id] = work
        queue.asyncAfter(deadline: .now() + BLEScannerTiming.cancellationFenceRelease, execute: work)
    }

    private func finishConnectionEnd(_ peripheral: CBPeripheral, outcome: ConnectionAttempt.End,
                                     cancel: Bool = false) {
        guard outcome != .ignored else { return }
        let id = peripheral.identifier
        if outcome == .ended {
            if let since = connectedSince.removeValue(forKey: id), !cancel,
               devices[id]?.tracking == .connect {
                // Peer-initiated drop (or link loss) of a connection we had.
                backoffs[id, default: ReconnectPolicy()].notePeerDisconnect(
                    connectedFor: clock().timeIntervalSince(since))
            }
            if connected.remove(id) != nil { emitLink(id, up: false) }
            connecting.remove(id)
            connectWatchdogs.removeValue(forKey: id)?.cancel()
            if cancel {
                // Fence callbacks/retries BEFORE asking CoreBluetooth to cancel.
                cancelling.insert(id)
                if let token = attempts[id]?.cancellationToken {
                    startCancellationFallback(peripheral, token: token)
                }
                if canUseBluetooth { central.cancelPeripheralConnection(peripheral) }
            } else {
                cancelling.remove(id)
            }
            if devices[id]?.tracking == .connect, retrievedIdentifiers.contains(id) {
                consecutiveConnectionFailures[id, default: 0] += 1
            }
        } else {
            // The watchdog already counted/ended this attempt. Only release the
            // cancellation fence; never clear connection state or its watchdog.
            cancelling.remove(id)
            cancellationFallbacks.removeValue(forKey: id)?.cancel()
        }
        if !cancelling.contains(id) {
            if devices[id]?.tracking != .connect {
                peripheral.delegate = nil
                peripherals.removeValue(forKey: id)
                cancellationFallbacks.removeValue(forKey: id)?.cancel()
                // Preserve late callback history if this identifier is re-added.
            } else if (consecutiveConnectionFailures[id] ?? 0) >= 3 {
                retrievedIdentifiers.remove(id)
                consecutiveConnectionFailures.removeValue(forKey: id)
                peripherals.removeValue(forKey: id)
                cancellationFallbacks.removeValue(forKey: id)?.cancel()
                // Preserve late callback history if this identifier is re-added.
                peripheral.delegate = nil
            }
        }
        if outcome == .ended || retries[id] == nil {
            // A settings update may have cancelled the original retry before
            // re-adding this device while cancellation was still pending.
            scheduleReconnect(id)
        } else if retries[id]?.ready == true {
            // Reuse the already elapsed backoff instead of scheduling twice.
            retries.removeValue(forKey: id)
            attemptConnection(id)
        }
        refreshReadTimer()
        refreshScan()
    }

    public func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        let id = peripheral.identifier
        guard error == nil, peripherals[id] === peripheral, let config = devices[id],
              SampleRouting.accepts(tracking: config.tracking, source: .connection,
                                    connected: connected.contains(id)) else { return }
        emit(id: config.id, rssi: RSSI.intValue)
    }
}
