import Foundation
import ProxCore
import ProxScreen

// Manual hardware tool only. No screen operation occurs during build or import.
let arguments = Array(CommandLine.arguments.dropFirst())
let screen = ScreenController()
do {
    switch arguments {
    case ["state"]:
        print("locked: \(screen.isLocked ? "yes" : "no")")
    case ["lock", "--i-can-unlock"]:
        try screen.lock()
        print("Display sleep requested")
    case ["unlock"]:
        guard let password = KeychainPasswordStore().read() else {
            fputs("Login password unavailable in Keychain.\n", stderr)
            exit(1)
        }
        switch try screen.unlock(password: password) {
        case .submitted: print("Unlock request completed; verify screen state manually")
        case .notAttempted: print("Lock screen not confirmed; nothing was typed")
        case .abandoned: print("Lock screen disappeared while typing; Return was not pressed")
        }
    default:
        fputs("Usage: ProxScreenCheck state | lock --i-can-unlock | unlock\nLock requires --i-can-unlock.\n", stderr)
        exit(64)
    }
} catch ScreenError.accessibilityDenied {
    fputs("Accessibility permission is required.\n", stderr)
    exit(1)
} catch {
    // Never print errors from password-dependent operations.
    fputs("Screen operation failed.\n", stderr)
    exit(1)
}
