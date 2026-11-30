import Foundation

public struct DeviceThresholds: Codable, Equatable {
    public var lockRSSI: Int
    public var unlockRSSI: Int
    public var lockDelay: TimeInterval
    public var lostTimeout: TimeInterval
    public var smoothing: Int

    public init(
        lockRSSI: Int = -70,
        unlockRSSI: Int = -45,
        lockDelay: TimeInterval = 5,
        lostTimeout: TimeInterval = 15,
        smoothing: Int = 5
    ) {
        self.lockRSSI = lockRSSI
        self.unlockRSSI = unlockRSSI
        self.lockDelay = lockDelay
        self.lostTimeout = lostTimeout
        self.smoothing = smoothing
    }

    private enum CodingKeys: String, CodingKey { case lockRSSI, unlockRSSI, lockDelay, lostTimeout, smoothing }

    /// Missing keys fall back to defaults; present keys with a wrong type still fail.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DeviceThresholds()
        lockRSSI = try c.decodeIfPresent(Int.self, forKey: .lockRSSI) ?? d.lockRSSI
        unlockRSSI = try c.decodeIfPresent(Int.self, forKey: .unlockRSSI) ?? d.unlockRSSI
        lockDelay = try c.decodeIfPresent(TimeInterval.self, forKey: .lockDelay) ?? d.lockDelay
        lostTimeout = try c.decodeIfPresent(TimeInterval.self, forKey: .lostTimeout) ?? d.lostTimeout
        smoothing = try c.decodeIfPresent(Int.self, forKey: .smoothing) ?? d.smoothing
    }
}

public final class DeviceTracker {
    private struct Sample {
        let rssi: Int
        let at: Date
    }

    private let thresholds: DeviceThresholds
    private var samples: [Sample] = []
    private var currentPresence: Presence = .unknown
    private var belowLockSince: Date?
    private var averageHistory: [(at: Date, value: Double)] = []

    public init(thresholds: DeviceThresholds) {
        self.thresholds = thresholds
    }

    /// Begin a fresh observation window, including smoothing and hysteresis state.
    public var latestRSSI: Int? { samples.last?.rssi }

    public func reset() {
        samples.removeAll()
        currentPresence = .unknown
        belowLockSince = nil
        averageHistory.removeAll()
    }

    public func ingest(rssi: Int, at: Date) {
        samples.append(Sample(rssi: rssi, at: at))
        let count = max(1, thresholds.smoothing)
        if samples.count > count {
            samples.removeFirst(samples.count - count)
        }
        let average = Double(samples.reduce(0) { $0 + $1.rssi }) / Double(samples.count)
        if average >= Double(thresholds.lockRSSI) {
            belowLockSince = nil
        } else if belowLockSince == nil {
            belowLockSince = at
        }
        averageHistory.append((at, average))
        let historyCutoff = at.addingTimeInterval(-(thresholds.lockDelay + thresholds.lostTimeout))
        while let first = averageHistory.first, first.at < historyCutoff {
            averageHistory.removeFirst()
        }
    }

    /// `screenLocked`: after a reset (presence `.unknown`), a locked screen requires the stricter
    /// unlock threshold before the device counts as near; averages between the lock and unlock
    /// thresholds stay `.unknown`.
    public func presence(at: Date, strictOffsetDB: Int, screenLocked: Bool = false) -> Presence {
        guard let latest = samples.last else { return .unknown }
        guard at.timeIntervalSince(latest.at) <= thresholds.lostTimeout else {
            currentPresence = .away
            belowLockSince = nil
            return currentPresence
        }

        let average = Double(samples.reduce(0) { $0 + $1.rssi }) / Double(samples.count)
        let lockThreshold = thresholds.lockRSSI + strictOffsetDB
        let unlockThreshold = thresholds.unlockRSSI + strictOffsetDB

        if currentPresence == .away {
            if average >= Double(unlockThreshold) {
                currentPresence = .near
                belowLockSince = nil
            }
            return currentPresence
        }

        if currentPresence == .unknown && screenLocked && average >= Double(lockThreshold) {
            if average >= Double(unlockThreshold) {
                currentPresence = .near
            }
            belowLockSince = nil
            return currentPresence
        }

        if average >= Double(lockThreshold) {
            belowLockSince = nil
            currentPresence = .near
            return currentPresence
        }

        let effectiveBelowLockSince: Date?
        if strictOffsetDB == 0 {
            effectiveBelowLockSince = belowLockSince
        } else {
            let thresholdStart = averageHistory.reversed().first(where: { $0.value >= Double(lockThreshold) })
                .map { $0.at }
            effectiveBelowLockSince = averageHistory.first(where: {
                $0.at > (thresholdStart ?? .distantPast) && $0.value < Double(lockThreshold)
            })?.at
        }
        if let effectiveBelowLockSince, at.timeIntervalSince(effectiveBelowLockSince) > thresholds.lockDelay {
            currentPresence = .away
        }
        return currentPresence
    }
}
