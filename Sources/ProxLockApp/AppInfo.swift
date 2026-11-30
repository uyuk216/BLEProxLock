import Foundation

/// Contact details shown in the 説明書 tab. Leave empty until the owner fills them in;
/// empty values are hidden and "お問い合わせ先は準備中です" is shown instead.
enum AppInfo {
    static let contactEmail = "uyudev.app@gmail.com"
    static let issuesURL = "https://github.com/uyuk216/BLEProxLock/issues"

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? L("開発版")
    }
}
