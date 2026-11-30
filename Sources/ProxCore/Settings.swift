import Foundation

public enum TrackingMode: String, Codable {
    case connect
    case advertise
}

public struct DeviceConfig: Codable, Identifiable {
    public let id: String
    public var name: String
    public var role: Role
    public var tracking: TrackingMode
    public var thresholds: DeviceThresholds

    public init(id: String, name: String, role: Role, tracking: TrackingMode, thresholds: DeviceThresholds) {
        self.id = id
        self.name = name
        self.role = role
        self.tracking = tracking
        self.thresholds = thresholds
    }

    private enum CodingKeys: String, CodingKey { case id, name, role, tracking, thresholds }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "名前なし"
        role = try c.decodeIfPresent(Role.self, forKey: .role) ?? .required
        tracking = try c.decodeIfPresent(TrackingMode.self, forKey: .tracking) ?? .connect
        thresholds = try c.decodeIfPresent(DeviceThresholds.self, forKey: .thresholds) ?? DeviceThresholds()
    }
}

public struct PlaceProfile: Codable, Identifiable {
    public var id: UUID
    public var name: String
    public var routerMACs: [String]
    public var mode: PlaceMode

    public init(id: UUID = UUID(), name: String, routerMACs: [String], mode: PlaceMode) {
        self.id = id
        self.name = name
        self.routerMACs = routerMACs
        self.mode = mode
    }

    private enum CodingKeys: String, CodingKey { case id, name, routerMACs, mode }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "場所"
        routerMACs = try c.decodeIfPresent([String].self, forKey: .routerMACs) ?? []
        mode = try c.decodeIfPresent(PlaceMode.self, forKey: .mode) ?? .normal
    }
}

/// What to do when the devices go away.
public enum AwayAction: String, Codable, CaseIterable { case lock, lockAndPause, pauseOnly }
/// What to do when the devices come back.
public enum NearAction: String, Codable, CaseIterable { case unlock, unlockAndPlay, playOnly }

public struct AppSettings: Codable {
    /// Bump when the stored format changes incompatibly.
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var devices: [DeviceConfig]
    public var places: [PlaceProfile]
    public var defaultMode: PlaceMode
    public var strictOffsetDB: Int
    public var awayAction: AwayAction
    public var nearAction: NearAction
    /// When true, a manual / external lock is never auto-unlocked for its whole episode.
    public var neverUnlockManualLocks: Bool = false
    /// Check GitHub Releases for updates at launch and every 24 h.
    public var autoCheckUpdates: Bool = true

    public init(devices: [DeviceConfig], places: [PlaceProfile], defaultMode: PlaceMode, strictOffsetDB: Int,
                awayAction: AwayAction = .lock, nearAction: NearAction = .unlock) {
        self.awayAction = awayAction
        self.nearAction = nearAction
        self.schemaVersion = Self.currentSchemaVersion
        self.devices = devices
        self.places = places
        self.defaultMode = defaultMode
        self.strictOffsetDB = strictOffsetDB
    }

    public static let initial = AppSettings(
        devices: [],
        places: [],
        defaultMode: .normal,
        strictOffsetDB: 10
    )

    public enum DecodingFailure: Error { case unsupportedSchemaVersion(Int) }

    private enum CodingKeys: String, CodingKey { case schemaVersion, devices, places, defaultMode, strictOffsetDB, awayAction, nearAction, neverUnlockManualLocks, autoCheckUpdates }

    /// Missing keys fall back to `initial`'s values. Data written by a newer schema is rejected
    /// so that it is never silently rewritten in an older format.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        guard version <= Self.currentSchemaVersion else { throw DecodingFailure.unsupportedSchemaVersion(version) }
        let d = AppSettings.initial
        schemaVersion = Self.currentSchemaVersion
        devices = try c.decodeIfPresent([DeviceConfig].self, forKey: .devices) ?? d.devices
        places = try c.decodeIfPresent([PlaceProfile].self, forKey: .places) ?? d.places
        defaultMode = try c.decodeIfPresent(PlaceMode.self, forKey: .defaultMode) ?? d.defaultMode
        strictOffsetDB = try c.decodeIfPresent(Int.self, forKey: .strictOffsetDB) ?? d.strictOffsetDB
        awayAction = try c.decodeIfPresent(AwayAction.self, forKey: .awayAction) ?? d.awayAction
        nearAction = try c.decodeIfPresent(NearAction.self, forKey: .nearAction) ?? d.nearAction
        neverUnlockManualLocks = try c.decodeIfPresent(Bool.self, forKey: .neverUnlockManualLocks) ?? false
        autoCheckUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? true
    }
}

public protocol SettingsStore {
    func load() -> AppSettings
    func save(_ s: AppSettings)
}

/// `load()` never writes the main key. If stored data cannot be decoded it is copied to a
/// backup key and `initial` is returned for in-memory use; the main key is replaced only by
/// an explicit `save` (a user edit).
public final class UserDefaultsSettingsStore: SettingsStore {
    private let defaults: UserDefaults
    private let key: String
    public private(set) var lastLoadFailed = false

    public var backupKey: String { key + ".backup" }

    public init(defaults: UserDefaults = .standard, key: String = "BLEProxLock.settings") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> AppSettings {
        lastLoadFailed = false
        guard let data = defaults.data(forKey: key) else { return .initial }
        do {
            return try JSONDecoder().decode(AppSettings.self, from: data)
        } catch {
            lastLoadFailed = true
            backUp(data)
            return .initial
        }
    }

    public func save(_ s: AppSettings) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        defaults.set(data, forKey: key)
    }

    private func backUp(_ data: Data) {
        if let existing = defaults.data(forKey: backupKey), existing != data {
            // Keep the earlier backup; store this one under a unique key.
            let stamp = Int(Date().timeIntervalSince1970)
            defaults.set(data, forKey: "\(backupKey).\(stamp)")
        } else {
            defaults.set(data, forKey: backupKey)
        }
    }
}
