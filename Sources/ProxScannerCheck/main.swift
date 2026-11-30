import Foundation
import ProxCore

// Hardware-only developer tool. The signed host must supply Bluetooth permission
// and NSBluetoothAlwaysUsageDescription; building this target does not use BLE.
private struct Options {
    var seconds: TimeInterval = 10
    var tracking: TrackingMode = .connect
    var ids: [String] = []
}

private enum ArgumentError: Error { case invalid(String) }

private func parse(_ args: [String]) throws -> Options {
    var options = Options()
    var index = 0
    while index < args.count {
        switch args[index] {
        case "--seconds":
            guard index + 1 < args.count, let seconds = Double(args[index + 1]),
                  seconds.isFinite, seconds > 0, seconds <= 86_400 else {
                throw ArgumentError.invalid("--seconds requires a number in (0, 86400]")
            }
            options.seconds = seconds
            index += 2
        case "--advertise":
            options.tracking = .advertise
            index += 1
        default:
            guard UUID(uuidString: args[index]) != nil else {
                throw ArgumentError.invalid("Expected a device UUID or supported option")
            }
            options.ids.append(args[index])
            index += 1
        }
    }
    guard !options.ids.isEmpty else { throw ArgumentError.invalid("Provide at least one device UUID") }
    return options
}

private func run(_ options: Options) {
    let configs = options.ids.map {
        DeviceConfig(id: $0, name: "", role: .required,
                     tracking: options.tracking, thresholds: DeviceThresholds())
    }
    let scanner = BLEScanner(devices: configs)
    let formatter = ISO8601DateFormatter() // Used only on scanner's serial queue.
    scanner.onSample = { id, rssi, at in
        print("\(formatter.string(from: at)),\(id),\(rssi)")
        fflush(stdout)
    }
    print("timestamp,device_id,rssi")
    fflush(stdout)
    withExtendedLifetime(scanner) {
        _ = DispatchSemaphore(value: 0).wait(timeout: .now() + options.seconds)
    }
    if !scanner.isAvailable {
        fputs("Bluetooth unavailable; check power and host Bluetooth permission.\n", stderr)
    }
}

do {
    run(try parse(Array(CommandLine.arguments.dropFirst())))
} catch ArgumentError.invalid(let message) {
    fputs("\(message)\nUsage: ProxScannerCheck [--seconds N] [--advertise] UUID [UUID ...]\n", stderr)
    exit(64)
} catch {
    fputs("Cannot parse arguments.\n", stderr)
    exit(64)
}
