import AppKit
import Foundation
import Security
import ProxCore

/// In-app updater backed by GitHub Releases (uyuk216/BLEProxLock).
/// Checks 10 s after launch and every 24 h (when 「アップデートを自動で確認」 is on), or on demand from the menu.
/// An update is installed only after: SHA-256 of the zip matches the published .sha256, the unzipped bundle has the
/// same CFBundleIdentifier, and its code signature satisfies the running app's designated requirement.
/// Installation never starts while the screen is locked (or an unlock is in progress); it waits for the unlock.
final class Updater {
    private weak var model: AppModel?
    private var timer: Timer?
    private var busy = false
    private var unlockObserver: NSObjectProtocol?

    private static let lastCheckKey = "UpdateLastCheck"
    private static let skippedKey = "UpdateSkippedVersion"

    init(model: AppModel) { self.model = model }

    // MARK: - Scheduling

    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.automaticCheckIfDue() }
        // Hourly wake-ups; the actual check happens once 24 h have passed since the last one.
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.automaticCheckIfDue() }
    }

    private func automaticCheckIfDue() {
        guard let model, model.settings.autoCheckUpdates else { return }
        let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date
        guard UpdateCheck.isCheckDue(lastCheck: last, now: Date()) else { return }
        check(manual: false)
    }

    /// Menu 「アップデートを確認…」.
    func checkNow() { check(manual: true) }

    // MARK: - Check

    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private func check(manual: Bool) {
        guard !busy else {
            if manual { showInfo(L("アップデートを確認しています。しばらくお待ちください。")) }
            return
        }
        busy = true
        let current = currentVersion
        let skipped = manual ? nil : UserDefaults.standard.string(forKey: Self.skippedKey)
        Task { @MainActor [weak self] in
            let result = await Self.fetchLatest(current: current, skipped: skipped)
            self?.finishCheck(result, manual: manual)
        }
    }

    private static func fetchLatest(current: String, skipped: String?) async -> Result<AvailableUpdate?, Error> {
        do {
            var req = URLRequest(url: UpdateCheck.latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("BLEProxLock-Updater", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw UpdateError.server }
            if http.statusCode == 404 { return .success(nil) } // No release published yet.
            guard http.statusCode == 200 else { throw UpdateError.server }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            return .success(UpdateCheck.evaluate(release, currentVersion: current, skippedVersion: skipped))
        } catch {
            return .failure(error)
        }
    }

    private func finishCheck(_ result: Result<AvailableUpdate?, Error>, manual: Bool) {
        busy = false
        switch result {
        case .failure(let error):
            // Automatic checks stay silent (offline, rate limit, ...); try again at the next hourly wake-up.
            if manual { showError(Self.message(for: error)) }
        case .success(nil):
            UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
            if manual {
                if ReleaseVersion(currentVersion) == nil {
                    showInfo(L("開発版のため、アップデートは確認できません。"))
                } else {
                    showInfo(Lf("BLEProxLock %@ は最新バージョンです。", currentVersion))
                }
            }
        case .success(let update?):
            UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
            offer(update)
        }
    }

    // MARK: - Offer

    private func offer(_ update: AvailableUpdate) {
        let alert = NSAlert()
        alert.messageText = Lf("BLEProxLock %@ が利用できます", update.version.description)
        var info = Lf("現在のバージョン: %@", currentVersion)
        if !update.notes.isEmpty { info += "\n\n" + update.notes }
        alert.informativeText = info
        alert.addButton(withTitle: L("インストールして再起動"))
        alert.addButton(withTitle: L("あとで"))
        alert.addButton(withTitle: L("このバージョンをスキップ"))
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            UserDefaults.standard.removeObject(forKey: Self.skippedKey)
            install(update)
        case .alertThirdButtonReturn:
            UserDefaults.standard.set(update.version.description, forKey: Self.skippedKey)
        default:
            break
        }
    }

    // MARK: - Download and verify

    private func install(_ update: AvailableUpdate) {
        guard !busy else { return }
        busy = true
        let appURL = Bundle.main.bundleURL
        Task { @MainActor [weak self] in
            let result: Result<URL, Error>
            do { result = .success(try await Self.downloadAndVerify(update, runningApp: appURL)) }
            catch { result = .failure(error) }
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let newApp): self.replaceWhenUnlocked(newApp: newApp, at: appURL)
            case .failure(let error): self.showError(Self.message(for: error))
            }
        }
    }

    private static func downloadAndVerify(_ update: AvailableUpdate, runningApp: URL) async throws -> URL {
        let path = runningApp.path
        guard !path.contains("/AppTranslocation/") else { throw UpdateError.translocated }
        guard FileManager.default.isWritableFile(atPath: runningApp.deletingLastPathComponent().path) else {
            throw UpdateError.notWritable
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("BLEProxLock-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        let zipName = update.zipURL.lastPathComponent
        let (shaData, shaResp) = try await URLSession.shared.data(from: update.shaURL)
        guard (shaResp as? HTTPURLResponse)?.statusCode == 200,
              let expected = UpdateCheck.parseSHA256(String(decoding: shaData, as: UTF8.self), expectedName: zipName) else {
            throw UpdateError.checksum
        }
        let (tmpZip, zipResp) = try await URLSession.shared.download(from: update.zipURL)
        guard (zipResp as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.server }
        let zip = work.appendingPathComponent(zipName)
        try FileManager.default.moveItem(at: tmpZip, to: zip)
        guard try UpdateCheck.sha256Hex(ofFile: zip) == expected else { throw UpdateError.checksum }

        let out = work.appendingPathComponent("unpacked", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path]) == 0 else { throw UpdateError.unzip }
        let newApp = out.appendingPathComponent(runningApp.lastPathComponent)
        let candidate = FileManager.default.fileExists(atPath: newApp.path) ? newApp : out.appendingPathComponent("BLEProxLock.app")
        guard FileManager.default.fileExists(atPath: candidate.path) else { throw UpdateError.unzip }

        guard let newID = Bundle(url: candidate)?.bundleIdentifier, newID == Bundle.main.bundleIdentifier else {
            throw UpdateError.identifier
        }
        try verifySignature(of: candidate, matches: runningApp)
        return candidate
    }

    /// The new bundle must satisfy the running app's designated requirement (same signing certificate and identifier).
    private static func verifySignature(of newApp: URL, matches runningApp: URL) throws {
        var selfCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(runningApp as CFURL, [], &selfCode) == errSecSuccess, let selfCode else {
            throw UpdateError.signature
        }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(selfCode, [], &requirement) == errSecSuccess, let requirement else {
            throw UpdateError.signature
        }
        var newCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(newApp as CFURL, [], &newCode) == errSecSuccess, let newCode else {
            throw UpdateError.signature
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(newCode, flags, requirement) == errSecSuccess else { throw UpdateError.signature }
    }

    @discardableResult
    private static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    // MARK: - Replace

    /// Never replaces the app while the screen is locked or an unlock may be in progress: waits for the unlock,
    /// then a few seconds more, and re-checks.
    private func replaceWhenUnlocked(newApp: URL, at appURL: URL) {
        if model?.isScreenLockedNow ?? false {
            guard unlockObserver == nil else { return }
            unlockObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                if let o = self.unlockObserver { DistributedNotificationCenter.default().removeObserver(o) }
                self.unlockObserver = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.replaceWhenUnlocked(newApp: newApp, at: appURL) }
            }
            return
        }
        do {
            try launchReplacer(newApp: newApp, at: appURL)
            NSApp.terminate(nil)
        } catch {
            showError(Self.message(for: error))
        }
    }

    private func launchReplacer(newApp: URL, at appURL: URL) throws {
        let work = newApp.deletingLastPathComponent().deletingLastPathComponent()
        let script = work.appendingPathComponent("install.sh")
        let backup = work.appendingPathComponent("previous-\(appURL.lastPathComponent)")
        let body = """
        #!/bin/sh
        # BLEProxLock updater: wait for the app to quit, swap the bundle, relaunch.
        PID="$1"; NEW="$2"; DEST="$3"; BACKUP="$4"
        i=0
        while /bin/kill -0 "$PID" 2>/dev/null; do
          /bin/sleep 0.5; i=$((i+1))
          [ "$i" -gt 120 ] && exit 1
        done
        /bin/mv "$DEST" "$BACKUP" || exit 1
        if ! /usr/bin/ditto "$NEW" "$DEST"; then
          /bin/rm -rf "$DEST"; /bin/mv "$BACKUP" "$DEST"; /usr/bin/open "$DEST"; exit 1
        fi
        /usr/bin/xattr -dr com.apple.quarantine "$DEST" 2>/dev/null
        /usr/bin/open "$DEST"
        exit 0

        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), newApp.path, appURL.path, backup.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw UpdateError.install }
    }

    // MARK: - Messages

    private func showInfo(_ text: String) {
        let alert = NSAlert()
        alert.messageText = L("アップデート")
        alert.informativeText = text
        alert.addButton(withTitle: L("OK"))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func showError(_ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("アップデートできませんでした")
        alert.informativeText = text
        alert.addButton(withTitle: L("OK"))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private static func message(for error: Error) -> String {
        if let e = error as? UpdateError { return e.text }
        if error is URLError { return L("インターネットに接続できないか、GitHub に接続できませんでした。") }
        if error is DecodingError { return L("リリース情報を読み取れませんでした。") }
        return error.localizedDescription
    }
}

enum UpdateError: Error {
    case server, checksum, unzip, identifier, signature, translocated, notWritable, install

    var text: String {
        switch self {
        case .server: return L("GitHub から正しい応答がありませんでした。しばらくしてからもう一度お試しください。")
        case .checksum: return L("ダウンロードしたファイルのチェックサムが一致しません。インストールを中止しました。")
        case .unzip: return L("ダウンロードしたファイルを展開できませんでした。")
        case .identifier: return L("ダウンロードしたアプリが BLEProxLock ではありません。インストールを中止しました。")
        case .signature: return L("ダウンロードしたアプリの署名が、このアプリの署名と一致しません。インストールを中止しました。")
        case .translocated: return L("アプリを「アプリケーション」フォルダに移動してから、もう一度お試しください。")
        case .notWritable: return L("アプリのあるフォルダに書き込めません。アプリを「アプリケーション」フォルダに移動してから、もう一度お試しください。")
        case .install: return L("インストールを開始できませんでした。")
        }
    }
}
