import AppKit
import Combine
import SwiftUI
import ProxCore

/// Native Settings window content: toolbar-style tabs (icon + label), one SwiftUI view per tab.
/// The window title follows the selected tab; selection stays in sync with `model.settingsTab`.
final class SettingsTabViewController: NSTabViewController {
    private let model: AppModel
    private var cancellable: AnyCancellable?
    private static let order: [SettingsTab] = [.devices, .places, .general, .manual]

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        canPropagateSelectedChildViewControllerTitle = false
        for tab in Self.order {
            let host = NSHostingController(rootView: SettingsPane(model: model, tab: tab))
            host.sizingOptions = []
            // Fixed size per tab; NSTabViewController animates the window height on switch (top-left kept).
            host.preferredContentSize = NSSize(width: Metrics.windowWidth, height: Self.height(tab))
            let item = NSTabViewItem(viewController: host)
            item.label = Self.title(tab)
            item.image = NSImage(systemSymbolName: Self.symbol(tab), accessibilityDescription: Self.title(tab))
            // NSToolbar requires string identifiers (a Swift enum here threw when the window opened).
            item.identifier = tab.rawValue
            addTabViewItem(item)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    static func title(_ tab: SettingsTab) -> String {
        switch tab {
        case .devices: return L("端末")
        case .places: return L("場所")
        case .general: return L("一般")
        case .manual: return L("説明書")
        }
    }
    /// Content height per tab. 端末/説明書/場所 scroll inside when longer; 一般 fits without scrolling.
    static func height(_ tab: SettingsTab) -> CGFloat {
        switch tab {
        case .devices, .manual: return Metrics.windowHeight
        case .general: return 700   // fits without scrolling, including 「アップデートを自動で確認」
        case .places: return 440
        }
    }
    static func symbol(_ tab: SettingsTab) -> String {
        switch tab {
        case .devices: return "iphone"
        case .places: return "house"
        case .general: return "gearshape"
        case .manual: return "book"
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        select(model.settingsTab)
        cancellable = model.$settingsTab.receive(on: RunLoop.main).sink { [weak self] tab in self?.select(tab) }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        updateTitle()
    }

    private func select(_ tab: SettingsTab) {
        guard let index = Self.order.firstIndex(of: tab), selectedTabViewItemIndex != index else { updateTitle(); return }
        selectedTabViewItemIndex = index
    }

    private func updateTitle() {
        view.window?.title = Self.title(model.settingsTab)
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let tab = (tabViewItem?.identifier as? String).flatMap(SettingsTab.init(rawValue:)), model.settingsTab != tab { model.settingsTab = tab }
        if let tab = (tabViewItem?.identifier as? String).flatMap(SettingsTab.init(rawValue:)) { view.window?.title = Self.title(tab) }
        // Don't start with the cursor blinking in the password field; focus only when clicked.
        DispatchQueue.main.async { [weak self] in self?.view.window?.makeFirstResponder(nil) }
    }
}

/// One tab's SwiftUI content, filling the window. Only the selected pane presents the alert.
private struct SettingsPane: View {
    @ObservedObject var model: AppModel
    let tab: SettingsTab

    var body: some View {
        content
            .frame(width: Metrics.windowWidth, height: SettingsTabViewController.height(tab), alignment: .top)
            .alert("確認してください", isPresented: Binding(get: { model.settingsTab == tab && model.message != nil },
                                                    set: { if !$0 { model.message = nil } })) {
                Button("OK") { model.message = nil }
            } message: { Text(model.message ?? "") }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .devices: DevicesTab(model: model)
        case .places: PlacesTab(model: model)
        case .general: GeneralTab(model: model)
        case .manual: ManualTab()
        }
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
                RSSIPresetPicker(lock: thr(\.lockRSSI), unlock: thr(\.unlockRSSI))
                if thr(\.unlockRSSI).wrappedValue <= thr(\.lockRSSI).wrappedValue {
                    Problem("解除の値がロックの値以下です。解除の値を上げてください")
                }
                OptionPicker(title: "ロックまでの待ち時間", value: thr(\.lockDelay), options: [2, 3, 5, 8, 10, 15, 30], format: "%ld 秒",
                             hint: "「遠い」がこの時間続いたらロックします")
                OptionPicker(title: "見失ったとみなす時間", value: thr(\.lostTimeout), options: [5, 10, 15, 20, 30, 60], format: "%ld 秒",
                             hint: "電波が届かないまま、この時間たつと「見えない」")
                OptionPicker(title: "平均する回数", value: thr(\.smoothing), options: [1, 2, 3, 4, 6, 8], format: "%ld 回",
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
                Text("各項目の意味は「説明書」タブにあります。")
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
                OptionPicker(title: "「早めにロック」の強さ",
                             value: Binding(get: { model.settings.strictOffsetDB },
                                            set: { v in model.update { $0.strictOffsetDB = v } }),
                             options: [5, 10, 15, 20], format: "%ld dB",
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

/// Menu picker over a short list of sensible values. A stored value outside the list is added
/// as an extra item so it still shows. Items carry the unit (read by VoiceOver too).
private struct OptionPicker<V>: View {
    let title: String
    @Binding var value: V
    let options: [Int]
    /// Localization key such as "%ld 秒".
    let format: String
    var hint: String? = nil
    let integer: (V) -> Int
    let make: (Int) -> V

    var body: some View {
        let current = integer(value)
        let items = options.contains(current) ? options : (options + [current]).sorted()
        Picker(L(title), selection: Binding(get: { integer(value) }, set: { value = make($0) })) {
            ForEach(items, id: \.self) { Text(verbatim: Lf(format, $0)).tag($0) }
        }
        .pickerStyle(.menu)
        .hint(hint)
    }
}

extension OptionPicker where V: BinaryInteger {
    init(title: String, value: Binding<V>, options: [Int], format: String, hint: String? = nil) {
        self.init(title: title, value: value, options: options, format: format, hint: hint,
                  integer: { Int($0) }, make: { V($0) })
    }
}

extension OptionPicker where V: BinaryFloatingPoint {
    init(title: String, value: Binding<V>, options: [Int], format: String, hint: String? = nil) {
        self.init(title: title, value: value, options: options, format: format, hint: hint,
                  integer: { Int($0) }, make: { V($0) })
    }
}

/// 「ロックする距離」: four big presets that set both thresholds at once.
private struct RSSIPresetPicker: View {
    @Binding var lock: Int
    @Binding var unlock: Int

    private struct Preset: Hashable { let name: String; let lock: Int; let unlock: Int }
    private static let presets = [
        Preset(name: "すぐ近く", lock: -55, unlock: -40),
        Preset(name: "近め", lock: -60, unlock: -45),
        Preset(name: "ふつう", lock: -65, unlock: -50),
        Preset(name: "遠め", lock: -72, unlock: -55),
    ]

    @State private var customChosen = false

    private func choose(_ i: Int) {
        guard i != Self.customTag else { customChosen = true; return }
        customChosen = false
        let p = Self.presets[i]
        // Order the writes so the unlock > lock clamp never fires in between.
        if p.lock < lock { lock = p.lock; unlock = p.unlock } else { unlock = p.unlock; lock = p.lock }
    }
    private static let customTag = -1

    var body: some View {
        let match = Self.presets.firstIndex { $0.lock == lock && $0.unlock == unlock }
        // A fifth segment 「カスタム」 shows the exact-value fields; a stored pair that matches no preset selects it.
        let isCustom = customChosen || match == nil
        VStack(alignment: .leading, spacing: Space.related) {
            Text(L("ロックする距離"))
            // The standard segmented control, at the largest system size available.
            Picker(L("ロックする距離"), selection: Binding<Int>(
                get: { isCustom ? Self.customTag : match! },
                set: { choose($0) })) {
                ForEach(Self.presets.indices, id: \.self) { i in
                    Text(L(Self.presets[i].name)).tag(i)
                }
                Text(L("カスタム")).tag(Self.customTag)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .modifier(LargestControlSize())
            .frame(maxWidth: .infinity)
            Text(verbatim: isCustom ? Lf("カスタム(%ld / %ld dBm)", lock, unlock)
                                    : Lf("%@(%ld / %ld dBm)", L(Self.presets[match!].name), lock, unlock))
                .foregroundStyle(.secondary)
            if isCustom {
                DBMField(title: "ロック: 弱いほど遠くでロック", value: $lock, range: -100...(-21),
                         hint: "これより弱くなると「遠い」。おすすめ -60〜-65 dBm")
                DBMField(title: "解除", value: $unlock, range: -99...(-20),
                         hint: "これより強くなると「近い」。ロックの値より 10 dB 以上強く")
            }
        }
    }
}

/// Exact dBm entry: a number field plus the system Stepper (one dB per click / arrow key).
private struct DBMField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var hint: String? = nil

    private static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .none
        f.allowsFloats = false
        return f
    }()

    var body: some View {
        LabeledContent(L(title)) {
            HStack(spacing: Space.tight) {
                TextField(L(title), value: Binding(get: { value },
                                                   set: { value = min(max($0, range.lowerBound), range.upperBound) }),
                          formatter: Self.formatter)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .font(.body.monospacedDigit())
                    .controlSize(.large)
                    .frame(width: 72)
                    .accessibilityValue(Lf("%ld dBm", value))
                Text(verbatim: "dBm").foregroundStyle(.secondary).accessibilityHidden(true)
                // The system stepper ignores control size; scale the same control up so it is easy to hit.
                Stepper(L(title), value: $value, in: range)
                    .labelsHidden()
                    .scaleEffect(1.6)
                    .frame(width: 26, height: 36)
                    .accessibilityValue(Lf("%ld dBm", value))
            }
        }
        .hint(hint)
    }
}

/// The largest standard control size the system offers (extraLarge exists from macOS 14).
private struct LargestControlSize: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14, *) { content.controlSize(.extraLarge) } else { content.controlSize(.large) }
    }
}
