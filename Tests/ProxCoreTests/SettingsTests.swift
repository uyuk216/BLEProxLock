import Foundation
import XCTest
@testable import ProxCore

final class SettingsTests: XCTestCase {
    func test_settings_roundTrip_throughCodable() throws {
        let settings = AppSettings(
            devices: [
                DeviceConfig(
                    id: "phone-1",
                    name: "iPhone",
                    role: .required,
                    tracking: .connect,
                    thresholds: DeviceThresholds(
                        lockRSSI: -72,
                        unlockRSSI: -48,
                        lockDelay: 8,
                        lostTimeout: 20,
                        smoothing: 7
                    )
                )
            ],
            places: [PlaceProfile(name: "家", routerMACs: ["aa:bb:cc:dd:ee:ff"], mode: .suspended)],
            defaultMode: .strict,
            strictOffsetDB: 12
        )

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)

        XCTAssertEqual(decoded.devices.count, 1)
        XCTAssertEqual(decoded.devices[0].id, "phone-1")
        XCTAssertEqual(decoded.devices[0].thresholds.lockRSSI, -72)
        XCTAssertEqual(decoded.devices[0].thresholds.smoothing, 7)
        XCTAssertEqual(decoded.places[0].name, "家")
        XCTAssertEqual(decoded.defaultMode, .strict)
        XCTAssertEqual(decoded.strictOffsetDB, 12)
    }

    func test_initialSettings_hasNormalDefaultMode() {
        XCTAssertEqual(AppSettings.initial.defaultMode, .normal)
    }

    func test_settingsJSON_neverContainsPassword() throws {
        let settings = AppSettings.initial
        let data = try JSONEncoder().encode(settings)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))

        XCTAssertFalse(json.localizedCaseInsensitiveContains("password"))
        XCTAssertFalse(json.contains("mac-login"))
    }
}


extension SettingsTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let name = "BLEProxLockTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return (defaults, name)
    }

    func test_encodedSettings_containSchemaVersion() throws {
        let data = try JSONEncoder().encode(AppSettings.initial)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, AppSettings.currentSchemaVersion)
    }

    func test_decoding_fillsMissingKeysWithDefaults() throws {
        let json = #"{"devices":[{"id":"phone","thresholds":{"lockRSSI":-75}}],"places":[{"name":"Office"}]}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.schemaVersion, AppSettings.currentSchemaVersion)
        XCTAssertEqual(s.devices[0].role, .required)
        XCTAssertEqual(s.devices[0].tracking, .connect)
        XCTAssertEqual(s.devices[0].thresholds.lockRSSI, -75)
        XCTAssertEqual(s.devices[0].thresholds.unlockRSSI, DeviceThresholds().unlockRSSI)
        XCTAssertEqual(s.devices[0].thresholds.smoothing, DeviceThresholds().smoothing)
        XCTAssertEqual(s.places[0].name, "Office")
        XCTAssertEqual(s.places[0].routerMACs, [])
        XCTAssertEqual(s.defaultMode, AppSettings.initial.defaultMode)
        XCTAssertEqual(s.strictOffsetDB, AppSettings.initial.strictOffsetDB)
    }

    func test_decoding_legacyDataWithoutSchemaVersionOrPlaceIDs() throws {
        let json = #"{"devices":[],"places":[{"name":"家","routerMACs":["aa:bb:cc:dd:ee:ff"],"mode":"suspended"}],"defaultMode":"strict","strictOffsetDB":5}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.places[0].mode, .suspended)
        XCTAssertEqual(s.defaultMode, .strict)
        XCTAssertEqual(s.strictOffsetDB, 5)
    }

    func test_decoding_oldDataDefaultsNeverUnlockManualLocksToFalse() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"devices":[]}"#.utf8))
        XCTAssertFalse(s.neverUnlockManualLocks)
    }

    func test_placeID_roundTrips() throws {
        let place = PlaceProfile(name: "A", routerMACs: [], mode: .normal)
        let s = AppSettings(devices: [], places: [place], defaultMode: .normal, strictOffsetDB: 0)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded.places[0].id, place.id)
    }

    func test_decoding_rejectsNewerSchema() {
        let json = #"{"schemaVersion":99,"devices":[]}"#
        XCTAssertThrowsError(try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)))
    }

    func test_store_undecodableData_isBackedUpAndNotOverwrittenByLoad() {
        let (defaults, _) = makeDefaults()
        let store = UserDefaultsSettingsStore(defaults: defaults, key: "settings")
        let corrupt = Data(#"{"devices":[{"id":5}]}"#.utf8)
        defaults.set(corrupt, forKey: "settings")
        let loaded = store.load()
        XCTAssertTrue(store.lastLoadFailed)
        XCTAssertEqual(loaded.places.count, AppSettings.initial.places.count)
        XCTAssertEqual(defaults.data(forKey: "settings"), corrupt)
        XCTAssertEqual(defaults.data(forKey: store.backupKey), corrupt)
        _ = store.load()
        XCTAssertEqual(defaults.data(forKey: "settings"), corrupt)
    }

    func test_store_saveAfterFailedLoad_writesMainKeyButKeepsBackup() throws {
        let (defaults, _) = makeDefaults()
        let store = UserDefaultsSettingsStore(defaults: defaults, key: "settings")
        let corrupt = Data("not json".utf8)
        defaults.set(corrupt, forKey: "settings")
        var s = store.load()
        s.strictOffsetDB = 3
        store.save(s)
        XCTAssertEqual(defaults.data(forKey: store.backupKey), corrupt)
        XCTAssertEqual(store.load().strictOffsetDB, 3)
        XCTAssertFalse(store.lastLoadFailed)
    }

    func test_store_secondDifferentFailure_keepsFirstBackup() {
        let (defaults, _) = makeDefaults()
        let store = UserDefaultsSettingsStore(defaults: defaults, key: "settings")
        defaults.set(Data("first".utf8), forKey: "settings"); _ = store.load()
        defaults.set(Data("second".utf8), forKey: "settings"); _ = store.load()
        XCTAssertEqual(defaults.data(forKey: store.backupKey), Data("first".utf8))
        let others = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(store.backupKey + ".") }
        XCTAssertEqual(others.count, 1)
    }

    func test_store_missingData_returnsInitialWithoutFailure() {
        let (defaults, _) = makeDefaults()
        let store = UserDefaultsSettingsStore(defaults: defaults, key: "settings")
        _ = store.load()
        XCTAssertFalse(store.lastLoadFailed)
        XCTAssertNil(defaults.data(forKey: store.backupKey))
    }
}
