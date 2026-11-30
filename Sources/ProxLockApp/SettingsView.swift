import AppKit
import SwiftUI
import ProxCore

/// Reports the NSWindow hosting the view so AppModel can tell the Settings window apart.
private struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = TrackingView()
        view.onWindow = onWindow
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class TrackingView: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        TabView(selection: $model.settingsTab) {
            DevicesTab(model: model).tabItem { Label("端末", systemImage: "iphone") }.tag(SettingsTab.devices)
            PlacesTab(model: model).tabItem { Label("場所", systemImage: "house") }.tag(SettingsTab.places)
            GeneralTab(model: model).tabItem { Label("一般", systemImage: "gearshape") }.tag(SettingsTab.general)
            ManualTab().tabItem { Label("説明書", systemImage: "book") }.tag(SettingsTab.manual)
        }
        // Opens at 760x600 (the size scripts/screenshots.sh captures) and can grow from there.
        .frame(minWidth: Metrics.windowWidth, idealWidth: Metrics.windowWidth, maxWidth: .infinity,
               minHeight: Metrics.windowHeight, idealHeight: Metrics.windowHeight, maxHeight: .infinity)
        .background(WindowAccessor { window in
            if let window {
                model.settingsWindow = window
                window.styleMask.insert(.resizable)
                window.contentMinSize = NSSize(width: Metrics.windowWidth, height: Metrics.windowHeight)
            }
        })
        .alert("確認してください", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: { Text(model.message ?? "") }
    }
}

/// The one spacing scale used by every tab (4 pt base).
enum Space {
    static let tight: CGFloat = 4     // name -> its definition, label -> secondary detail
    static let related: CGFloat = 8   // items in one group
    static let paragraph: CGFloat = 12 // between paragraphs / section title -> content
    static let group: CGFloat = 16    // between groups
    static let section: CGFloat = 24  // between sections, page margin (説明書)
}

/// Fixed control metrics so rows line up across tabs.
enum Metrics {
    static let windowWidth: CGFloat = 760
    static let windowHeight: CGFloat = 600
    static let numberWidth: CGFloat = 44     // value column before a stepper (right-aligned digits)
    static let unitWidth: CGFloat = 36       // unit column right after the value
    static let stepperHeight: CGFloat = 28
    static let stepperHalfWidth: CGFloat = 30
    static let rssiWidth: CGFloat = 72       // RSSI column in the nearby list
    static let nearbyMinWidth: CGFloat = 330
    static let editorMinWidth: CGFloat = 429
    static let addButtonWidth: CGFloat = 64
    static let rowMinHeight: CGFloat = 24
}

extension View {
    /// Explanation for a control: tooltip for pointer users and the accessibility hint for VoiceOver.
    /// (Small captions under every control read as noise, so explanations are not drawn.)
    fileprivate func hint(_ text: String?) -> some View {
        let t = text.map(L) ?? ""
        return self.help(t).accessibilityHint(t)
    }
}

/// Inline problem: icon + cause + fix, never color alone.
private struct Problem: View {
    let text: String
    init(_ text: String) { self.text = L(text) }
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.callout).foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct DevicesTab: View {
    @ObservedObject var model: AppModel

    var body: some View {
        // Two columns, like the original layout: registered devices on the left, nearby devices on the
        // right, each scrolling on its own so the editor never scrolls away with the discovery list.
        HStack(spacing: 0) {
            Form {
                if model.settings.devices.isEmpty {
                    Section("登録済みの端末") {
                        VStack(alignment: .leading, spacing: Space.related) {
                            Text("端末が未登録のため、自動ロックは動いていません。")
                            Text("右の「近くの端末」で、いつも持ち歩く iPhone の「追加」を押してください。").foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(model.settings.devices) { device in
                    DeviceEditor(model: model, deviceID: device.id)
                }
            }
            .formStyle(.grouped)
            .frame(minWidth: Metrics.editorMinWidth, maxWidth: .infinity)
            .layoutPriority(1)
            Divider()
            Form {
                Section {
                    let candidates = model.discovered.filter { d in !model.settings.devices.contains { $0.id == d.id } }
                    if model.warnings.contains(.bluetooth) {
                        Problem("Bluetoothが使えないため探せません。Bluetoothをオンにし、このアプリを許可してください。")
                        Button("Bluetoothの設定を開く") { model.perform(AppWarning.bluetooth.fix!) }
                    } else if candidates.isEmpty {
                        HStack(spacing: Space.related) {
                            ProgressView().controlSize(.small)
                            Text("探しています").foregroundStyle(.secondary)
                        }
                        .hint("見つからないときは、端末の Bluetooth がオンか確認し、Mac の近くに置いてください。")
                    }
                    ForEach(candidates, id: \.id) { d in
                        let name = d.name ?? L("名前のない端末")
                        // Same-name devices are told apart by the end of their CoreBluetooth id.
                        let shortID = "…" + String(d.id.suffix(4))
                        let spoken = [name, shortID, d.isApple ? L("Apple 製") : nil].compactMap { $0 }.joined(separator: ", ")
                        HStack(spacing: Space.related) {
                            // Name on its own line so it is not squeezed; the id suffix goes underneath.
                            VStack(alignment: .leading, spacing: 2) {
                                Text(name).lineLimit(1).truncationMode(.tail)
                                    .foregroundStyle(d.name == nil ? .secondary : .primary)
                                HStack(spacing: Space.tight) {
                                    Text(verbatim: "ID " + shortID).font(.subheadline.monospacedDigit())
                                    if d.isApple {
                                        Image(systemName: "apple.logo").font(.subheadline).help(L("Apple 製"))
                                    }
                                }
                                .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(d.id)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(spoken)
                            Text(Lf("%ld dBm", d.rssi)).font(.body.monospacedDigit()).foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(width: Metrics.rssiWidth, alignment: .trailing)
                                .accessibilityHidden(true)
                            Button { model.addDevice(d) } label: {
                                Text("追加").frame(width: Metrics.addButtonWidth - 16)
                            }
                            .accessibilityLabel(Lf("「%@」を追加、%@", spoken, Lf("%ld dBm", d.rssi)))
                        }
                        .frame(minHeight: Metrics.rowMinHeight)
                    }
                } header: {
                    Text("近くの端末(電波が強い順)")
                        .hint("いつも持ち歩く iPhone などを追加します。追加した端末は左で設定します。")
                }
            }
            .formStyle(.grouped)
            .frame(minWidth: Metrics.nearbyMinWidth, idealWidth: Metrics.nearbyMinWidth, maxWidth: 480)
        }
        // Discovery stops when the Settings window closes (see AppModel), not on tab switches.
        .onAppear { model.startDiscovery() }
    }
}

private struct DeviceEditor: View {
    @ObservedObject var model: AppModel
    let deviceID: String
    @State private var confirmDelete = false

    /// Looked up on every access so a deleted device can never be indexed out of range.
    private var index: Int? { model.settings.devices.firstIndex { $0.id == deviceID } }

    private func binding<T>(_ kp: WritableKeyPath<DeviceConfig, T>, fallback: T) -> Binding<T> {
        Binding(get: { index.map { model.settings.devices[$0][keyPath: kp] } ?? fallback },
                set: { v in model.update { s in
                    guard let i = s.devices.firstIndex(where: { $0.id == deviceID }) else { return }
                    s.devices[i][keyPath: kp] = v
                } })
    }
    private func thr<T>(_ kp: WritableKeyPath<DeviceThresholds, T>) -> Binding<T> {
        Binding(get: { (index.map { model.settings.devices[$0].thresholds } ?? DeviceThresholds())[keyPath: kp] },
                set: { v in model.update { s in
                    guard let i = s.devices.firstIndex(where: { $0.id == deviceID }) else { return }
                    s.devices[i].thresholds[keyPath: kp] = v
                    var t = s.devices[i].thresholds
                    // Keep unlockRSSI strictly greater than lockRSSI by clamping the other value.
                    if t.unlockRSSI <= t.lockRSSI {
                        if kp == \DeviceThresholds.lockRSSI { t.unlockRSSI = min(t.lockRSSI + 1, -20) ; t.lockRSSI = min(t.lockRSSI, t.unlockRSSI - 1) }
                        else { t.lockRSSI = max(t.unlockRSSI - 1, -100); t.unlockRSSI = max(t.unlockRSSI, t.lockRSSI + 1) }
                        s.devices[i].thresholds = t
                    }
                } })
    }

    var body: some View {
        if let index {
            Section {
                Picker("役割", selection: binding(\.role, fallback: .required)) {
                    Text("必須").tag(Role.required); Text("グループ").tag(Role.group); Text("無視").tag(Role.ignored)
                }
                .hint(roleHint(model.settings.devices[index].role))
                Picker("追跡方式", selection: binding(\.tracking, fallback: .connect)) {
                    Text("接続(iPhone 向け・安定して測れる)").tag(TrackingMode.connect)
                    Text("広告(接続せず、端末が出す電波を受け取るだけ。Apple Watch など向け)").tag(TrackingMode.advertise)
                }
                ValueStepper(title: "ロックする電波の強さ", value: thr(\.lockRSSI), range: -100...(-21), step: 1, format: "%ld dBm",
                             hint: "これより弱くなると「遠い」。おすすめ -60〜-65 dBm")
                ValueStepper(title: "解除する電波の強さ", value: thr(\.unlockRSSI), range: -99...(-20), step: 1, format: "%ld dBm",
                             hint: "これより強くなると「近い」。ロックの値より 10 dB 以上強く")
                if thr(\.unlockRSSI).wrappedValue <= thr(\.lockRSSI).wrappedValue {
                    Problem("解除の値がロックの値以下です。解除の値を上げてください")
                }
                ValueStepper(title: "ロックまでの待ち時間", value: thr(\.lockDelay), range: 0...120, step: 1, format: "%ld 秒",
                             hint: "「遠い」がこの時間続いたらロックします")
                ValueStepper(title: "見失ったとみなす時間", value: thr(\.lostTimeout), range: 5...300, step: 5, format: "%ld 秒",
                             hint: "電波が届かないまま、この時間たつと「見えない」")
                ValueStepper(title: "平均する回数", value: thr(\.smoothing), range: 1...20, step: 1, format: "%ld 回",
                             hint: "直近の測定を平均します。大きいほど安定し、反応は遅くなります")
                let name = model.settings.devices[index].name
                Button(Lf("「%@」の登録を削除", name), role: .destructive) { confirmDelete = true }
                    .confirmationDialog(Lf("「%@」の登録を削除しますか?", name), isPresented: $confirmDelete) {
                        // Cancel is the default (Return / Escape); the destructive button never is.
                        Button(L("キャンセル"), role: .cancel) {}.keyboardShortcut(.defaultAction)
                        Button(Lf("「%@」の登録を削除", name), role: .destructive) {
                            model.update { $0.devices.removeAll { $0.id == deviceID } }
                        }
                    } message: {
                        Text(L("この端末の設定は消え、ロックの判断に使われなくなります。"))
                    }
            } header: {
                Text(model.settings.devices[index].name)
            } footer: {
                Text("項目にポインタを置くと説明が出ます。詳しくは「説明書」タブへ。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

private func roleHint(_ role: Role) -> String {
    switch role {
    case .required: return L("この端末が離れるとロックします")
    case .group: return L("「グループ」の端末がすべて離れるとロックします")
    case .ignored: return L("ロックの判断に使いません")
    }
}

private struct PlacesTab: View {
    @ObservedObject var model: AppModel
    @State private var newName = ""
    @State private var pendingDelete: PlaceProfile?

    var body: some View {
        Form {
            Section {
                if model.settings.places.isEmpty {
                    Text("まだありません。家などで自動ロックを止めたいときは、その場所で下の「この場所を登録」を押してください。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(model.settings.places) { place in
                    HStack {
                        Picker(place.name, selection: Binding(
                            get: { model.settings.places.first { $0.id == place.id }?.mode ?? place.mode },
                            set: { v in model.update { s in
                                guard let i = s.places.firstIndex(where: { $0.id == place.id }) else { return }
                                s.places[i].mode = v
                            } })) {
                            Text("自動ロックしない").tag(PlaceMode.suspended)
                            Text("自動ロックする").tag(PlaceMode.normal)
                            Text("自動ロックする(早めにロック・すぐ近くで解除)").tag(PlaceMode.strict)
                        }
                        Button(role: .destructive) { pendingDelete = place } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help(Lf("「%@」を削除", place.name))
                        .accessibilityLabel(Lf("「%@」を削除", place.name))
                    }
                }
            } header: {
                Text("登録済みの場所")
                    .hint("「早めにロック」の強さは「一般」タブで変えられます。")
            }
            Section {
                TextField("場所の名前", text: $newName, prompt: Text("例: 家"))
                Button("この場所を登録") {
                    model.registerCurrentPlace(name: newName.isEmpty ? L("新しい場所") : newName)
                    newName = ""
                }
                if let mac = model.routerMAC {
                    Text(Lf("接続中のルーター: %@(今の場所: %@)", mac, model.placeName))
                        .foregroundStyle(.secondary)
                } else {
                    Text("接続中のルーターを確認しています。数秒たっても変わらないときは、Wi-Fi などのネットワークにつながっているか確認してください。")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("今いる場所を登録")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(Lf("「%@」を削除しますか?", pendingDelete?.name ?? ""),
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { place in
            Button(L("キャンセル"), role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button(Lf("「%@」を削除", place.name), role: .destructive) {
                model.update { $0.places.removeAll { $0.id == place.id } }
            }
        } message: { _ in
            Text(L("この場所では、既定のモードで動くようになります。"))
        }
    }
}

private struct GeneralTab: View {
    @ObservedObject var model: AppModel
    @State private var password = ""
    @State private var language = AppLanguage.current
    @State private var askRestart = false
    @State private var confirmPasswordDelete = false

    var body: some View {
        Form {
            Section("動作") {
                Picker("既定のモード", selection: Binding(
                    get: { model.settings.defaultMode },
                    set: { v in model.update { $0.defaultMode = v } })) {
                    Text("自動ロックしない").tag(PlaceMode.suspended)
                    Text("自動ロックする").tag(PlaceMode.normal)
                    Text("自動ロックする(早めにロック・すぐ近くで解除)").tag(PlaceMode.strict)
                }
                .hint("「場所」に登録していない場所で使うモード")
                ValueStepper(title: "「早めにロック」の強さ",
                             value: Binding(get: { model.settings.strictOffsetDB },
                                            set: { v in model.update { $0.strictOffsetDB = v } }),
                             range: 0...30, step: 1, format: "%ld dB",
                             hint: "「早めにロック」の場所で、ロックと解除の電波の強さを、この分だけ厳しくします")
                Picker("離れたとき", selection: Binding(
                    get: { model.settings.awayAction },
                    set: { v in model.update { $0.awayAction = v } })) {
                    Text("ロックだけする").tag(AwayAction.lock)
                    Text("ロックしてメディアを停止").tag(AwayAction.lockAndPause)
                    Text("メディアの停止だけ").tag(AwayAction.pauseOnly)
                }
                Picker("近づいたとき", selection: Binding(
                    get: { model.settings.nearAction },
                    set: { v in model.update { $0.nearAction = v } })) {
                    Text("ロックを解除する").tag(NearAction.unlock)
                    Text("解除してメディアを再生").tag(NearAction.unlockAndPlay)
                    Text("メディアの再生だけ").tag(NearAction.playOnly)
                }
                Toggle("手動でロックしたときは自動で解除しない", isOn: Binding(
                    get: { model.settings.neverUnlockManualLocks },
                    set: { v in model.update { $0.neverUnlockManualLocks = v } }))
                    .hint("メニューの「今すぐロック」や Control+Command+Q でロックしたときは、端末が近づいても解除しません")
            }
            Section("アプリ") {
                // Always contains "Language" so the picker can be found in any UI language.
                Picker(L("言語 / Language"), selection: $language) {
                    ForEach(AppLanguage.allCases) { Text(verbatim: $0.displayName).tag($0) }
                }
                .onChange(of: language) { lang in
                    lang.save()
                    askRestart = true
                }
                Toggle("ログイン時に起動", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                Toggle(L("アップデートを自動で確認"), isOn: Binding(
                    get: { model.settings.autoCheckUpdates },
                    set: { v in model.update { $0.autoCheckUpdates = v } }))
                    .hint(L("起動時と24時間ごとに GitHub で新しいバージョンを確認します"))
                if let note = model.launchHint {
                    // Rare state that needs action, so it is shown (icon + words), not only a tooltip.
                    Label(note, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            .alert(L("言語を変更しました"), isPresented: $askRestart) {
                Button(L("今すぐ再起動")) { relaunchApp() }
                Button(L("あとで"), role: .cancel) {}
            } message: {
                Text(L("新しい言語は BLEProxLock を再起動すると反映されます。"))
            }
            Section {
                LabeledContent(L("状態")) {
                    Label(model.passwordRegistered ? L("登録済み — 自動解除に使います") : L("未登録 — 自動解除しません"),
                          systemImage: model.passwordRegistered ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(model.passwordRegistered ? Color.primary : Color.secondary)
                }
                LabeledContent(model.passwordRegistered ? L("新しいパスワード") : L("パスワード")) {
                    SecureField(text: $password, prompt: Text("Mac のログインパスワード")) {
                        Text(model.passwordRegistered ? L("新しいパスワード") : L("パスワード"))
                    }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .onSubmit(savePassword)
                }
                HStack(spacing: Space.related) {
                    if model.passwordRegistered {
                        Button("削除", role: .destructive) { confirmPasswordDelete = true }
                            .accessibilityLabel(L("パスワードを削除"))
                            .confirmationDialog(L("パスワードを削除しますか?"), isPresented: $confirmPasswordDelete) {
                                Button(L("キャンセル"), role: .cancel) {}.keyboardShortcut(.defaultAction)
                                Button(L("パスワードを削除"), role: .destructive) { model.clearPassword() }
                            } message: {
                                Text(L("削除すると、端末が近づいても自動で解除しなくなります。"))
                            }
                    }
                    Spacer()
                    Button(model.passwordRegistered ? L("更新") : L("登録"), action: savePassword)
                        .keyboardShortcut(.defaultAction)
                        .disabled(password.isEmpty)
                }
            } header: {
                Text("ログインパスワード")
            } footer: {
                Text("パスワードは macOS のキーチェーンに保存されます。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func savePassword() {
        guard !password.isEmpty else { return }
        model.savePassword(password)
        password = ""
    }
}

/// A larger, keyboard-adjustable stepper. The value is the primary element (body, monospaced digits,
/// fixed right-aligned column) with its unit in secondary next to it; the joined control follows
/// with "decrease" (chevron.down) on the left and "increase" (chevron.up) on the right.
private struct ValueStepper<V: Strideable & Comparable>: View where V.Stride: ExpressibleByIntegerLiteral {
    let title: String
    @Binding var value: V
    let range: ClosedRange<V>
    let step: V.Stride
    /// Localization key such as "%ld dBm"; the localized text minus "%ld" is the unit.
    let format: String
    var hint: String? = nil
    let integer: (V) -> Int

    private var canDecrease: Bool { value > range.lowerBound }
    private var canIncrease: Bool { value < range.upperBound }
    private func decrease() { if canDecrease { value = max(range.lowerBound, value.advanced(by: -step)) } }
    private func increase() { if canIncrease { value = min(range.upperBound, value.advanced(by: step)) } }
    private var unit: String { L(format).replacingOccurrences(of: "%ld", with: "").trimmingCharacters(in: .whitespaces) }

    var body: some View {
        // A plain centered row: LabeledContent aligns the label to the top of the taller control.
        HStack(alignment: .center) {
            Text(L(title))
            Spacer(minLength: Space.related)
            HStack(spacing: Space.related) {
                HStack(alignment: .firstTextBaseline, spacing: Space.tight) {
                    Text(verbatim: String(integer(value)))
                        .font(.body.monospacedDigit())
                        .lineLimit(1)
                        .frame(width: Metrics.numberWidth, alignment: .trailing)
                    Text(verbatim: unit)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: Metrics.unitWidth, alignment: .leading)
                }
                HStack(spacing: 0) {
                    half("chevron.down", enabled: canDecrease, action: decrease)
                    Divider().frame(height: Metrics.stepperHeight - 10)
                    half("chevron.up", enabled: canIncrease, action: increase)
                }
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .focusable()
            .onMoveCommand { direction in
                switch direction {
                case .up, .right: increase()
                case .down, .left: decrease()
                @unknown default: break
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L(title))
            .accessibilityValue(Lf(format, integer(value)))
            .accessibilityHint(hint.map(L) ?? "")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: increase()
                case .decrement: decrease()
                @unknown default: break
                }
            }
        }
        .help(hint.map(L) ?? "")
    }

    private func half(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: Metrics.stepperHalfWidth, height: Metrics.stepperHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(StepperHalfStyle())
        .disabled(!enabled)
        // The pair is reached as one adjustable element (arrow keys / VoiceOver adjust), not per half.
        .focusable(false)
        .accessibilityHidden(true)
    }
}

extension ValueStepper where V: BinaryInteger {
    init(title: String, value: Binding<V>, range: ClosedRange<V>, step: V.Stride, format: String, hint: String? = nil) {
        self.init(title: title, value: value, range: range, step: step, format: format, hint: hint, integer: { Int($0) })
    }
}

extension ValueStepper where V: BinaryFloatingPoint {
    init(title: String, value: Binding<V>, range: ClosedRange<V>, step: V.Stride, format: String, hint: String? = nil) {
        self.init(title: title, value: value, range: range, step: step, format: format, hint: hint, integer: { Int($0) })
    }
}

/// Plain segment that darkens while pressed and dims when disabled, like a native stepper half.
private struct StepperHalfStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // Secondary to the value; disabled uses the system disabled-text color (works in light and dark).
            .foregroundStyle(isEnabled ? Color.secondary : Color(nsColor: .disabledControlTextColor))
            .background(configuration.isPressed ? Color.primary.opacity(0.12) : Color.clear)
    }
}
