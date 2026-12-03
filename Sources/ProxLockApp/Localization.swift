import AppKit
import Foundation

/// Looks up a UI string in Bundle.main's Localizable.strings. Keys are the Japanese source strings
/// (development language ja); a missing key falls back to the Japanese text itself.
func L(_ key: String) -> String {
    NSLocalizedString(key, bundle: .main, comment: "")
}

/// Localized format string (keys use %@ / %ld) filled with `args`.
func Lf(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), locale: Locale.current, arguments: args)
}

/// UI language choice. `system` removes the app's AppleLanguages override.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = ""
    case ja, en
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case ko, es, fr, de

    var id: String { rawValue }

    /// Each language in its own name (not translated); "system" follows the current UI language.
    var displayName: String {
        switch self {
        case .system: return L("システムに合わせる")
        case .ja: return "日本語"
        case .en: return "English"
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .ko: return "한국어"
        case .es: return "Español"
        case .fr: return "Français"
        case .de: return "Deutsch"
        }
    }

    private static let key = "AppleLanguages"

    /// The choice stored in this app's own defaults domain (ignores the global AppleLanguages).
    static var current: AppLanguage {
        guard let id = Bundle.main.bundleIdentifier,
              let langs = UserDefaults.standard.persistentDomain(forName: id)?[key] as? [String],
              let first = langs.first else { return .system }
        return AppLanguage(rawValue: first) ?? .system
    }

    func save() {
        if self == .system { UserDefaults.standard.removeObject(forKey: Self.key) }
        else { UserDefaults.standard.set([rawValue], forKey: Self.key) }
    }
}

/// Starts a new instance of the app shortly after this one quits.
func relaunchApp() {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/sh")
    // $0 is the bundle path; the delay lets this instance exit before the new one starts.
    task.arguments = ["-c", "sleep 2; /usr/bin/open -n \"$0\"", Bundle.main.bundlePath]
    try? task.run()
    NSApp.terminate(nil)
}
