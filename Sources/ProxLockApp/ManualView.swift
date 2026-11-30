import SwiftUI

/// 説明書 tab: a short, scrollable user manual plus contact info.
struct ManualTab: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                ManualSection("仕組み") {
                    Para("iPhone などの Bluetooth の電波の強さ(RSSI, 単位 dBm)を 0.25 秒ごとに見て、離れたら Mac をロックし、近づいたら解除します。値は 0 に近いほど強く(近く)、-100 に近いほど弱く(遠く)なります。")
                }
                ManualSection("はじめての設定") {
                    Steps([
                        "「端末」タブの「近くの端末」から iPhone を追加し、役割を「必須」にします。",
                        "「一般」タブでログインパスワードを登録します(自動解除を使う場合)。",
                        "システム設定で Bluetooth・アクセシビリティ・ローカルネットワークを許可します。",
                        "家など自動ロックが要らない場所では「場所」タブで登録し、「自動ロックしない」にします。",
                        "実際に離れたり近づいたりして、メニューの RSSI を見ながら値を調整します。",
                    ])
                }
                ManualSection("各項目の意味") {
                    Term("ロックする電波の強さ", "これより弱くなると「遠い」と判断します。")
                    Term("解除する電波の強さ", "これより強くなると「近い」と判断します。ロックする電波の強さとの間では判断を変えません(揺れ防止)。")
                    Term("ロックまでの待ち時間", "「遠い」がこの秒数続いたらロックします。")
                    Term("見失ったとみなす時間", "電波がこの秒数届かないと「見えない」になります。")
                    Term("平均する回数", "直近 N 回の平均で判断します。1 回は約0.25 秒なので、N 回 ≈ N×0.25 秒分です(例: 4 で約1秒)。大きいほど安定し、反応は遅くなります。")
                    Term("役割", "必須: この端末が遠いとロック。グループ: グループ全部が遠いとロック。無視: 判断に使いません。")
                    Term("追跡方式", "接続: 端末とつないで測ります(iPhone 向け、安定)。広告: 端末が出す電波を聞くだけです。")
                    Term("場所の動作", "接続中のルーターで場所を見分けます。「自動ロックしない」: 家などで使います(メディアの停止は動きます)。「自動ロックする」: 端末ごとの値で判断します。「早めにロック」: 少し離れただけでロックし、すぐ近くまで来ないと解除しません。強さは「一般」タブで変えられます。")
                    Term("離れたとき/近づいたとき", "ロック・解除に加えて、メディアの停止・再開を選べます(メディアの操作は macOS 14 以降)。")
                }
                ManualSection("おすすめの値") {
                    ValueList([
                        ("ロックする電波の強さ", "-60〜-65 dBm"),
                        ("解除する電波の強さ", "-45〜-50 dBm(ロックする電波の強さより 10 dB 以上強く)"),
                        ("ロックまでの待ち時間", "3〜5 秒"),
                        ("見失ったとみなす時間", "10〜15 秒"),
                        ("平均する回数", "2〜4 回"),
                    ])
                }
                ManualSection("困ったときは") {
                    Trouble("動かない", fix: "システム設定 →「プライバシーとセキュリティ」で Bluetooth・アクセシビリティ・ローカルネットワークを許可してください。")
                    Trouble("解除されない", fix: "「一般」でパスワードが「登録済み」か確認してください。")
                    Trouble("家でロックされる", fix: "「場所」で家を登録し「自動ロックしない」にしてください。")
                    Trouble("手動ロックで解除したくない", fix: "「一般」の「手動でロックしたときは自動で解除しない」をオンにしてください。")
                    Trouble("急にロックされる", fix: "「ロックする電波の強さ」を下げる(-65 など)か、「ロックまでの待ち時間」や「平均する回数」を増やしてください。")
                }
                ManualSection("安全について") {
                    Bullet("端末を持った人が Mac の近くにいれば解除できます。端末を貸すときは注意してください。")
                    Bullet("パスワードは macOS のキーチェーンに保存されます。")
                    Bullet("FileVault の代わりにはなりません。ディスクの暗号化は別に有効にしてください。")
                }
                ManualSection("お問い合わせ") {
                    ContactInfo()
                }
                Text(verbatim: "BLEProxLock \(AppInfo.version)").font(.callout).foregroundStyle(.secondary)
            }
            // Reading column (~600 pt), reflows when the window is resized, left-aligned.
            .frame(maxWidth: ManualMetrics.readingWidth, alignment: .leading)
            .padding(Space.section)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ContactInfo: View {
    var body: some View {
        let mail = AppInfo.contactEmail
        let issues = AppInfo.issuesURL
        if mail.isEmpty && issues.isEmpty {
            Para("お問い合わせ先は準備中です")
        } else {
            if !mail.isEmpty, let url = URL(string: "mailto:\(mail)") {
                Link(destination: url) { Label(mail, systemImage: "envelope") }
            }
            if !issues.isEmpty, let url = URL(string: issues) {
                Link(destination: url) { Label { Text(verbatim: "GitHub Issues") } icon: { Image(systemName: "ladybug") } }
            }
        }
    }
}

private struct ManualSection<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = L(title); self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Space.paragraph) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            content
        }
    }
}

/// Body copy: system body font, ~4 pt leading, wraps instead of truncating.
private extension Text {
    func manualBody() -> some View {
        self.font(.body).lineSpacing(ManualMetrics.lineSpacing).fixedSize(horizontal: false, vertical: true)
    }
}

enum ManualMetrics {
    static let lineSpacing: CGFloat = 4
    static let readingWidth: CGFloat = 600
}

private struct Para: View {
    let text: String
    init(_ text: String) { self.text = L(text) }
    var body: some View { Text(text).manualBody() }
}

private struct Bullet: View {
    let text: String
    init(_ text: String) { self.text = L(text) }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.related) {
            Text(verbatim: "•").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).manualBody()
        }
    }
}

/// A troubleshooting item: the problem as a heading, the fix as a paragraph.
private struct Trouble: View {
    let problem: String
    let fix: String
    init(_ problem: String, fix: String) { self.problem = L(problem); self.fix = L(fix) }
    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text(problem).font(.headline)
            Text(fix).manualBody()
        }
        .accessibilityElement(children: .combine)
    }
}

private struct Term: View {
    let name: String
    let text: String
    init(_ name: String, _ text: String) { self.name = L(name); self.text = L(text) }
    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text(name).font(.headline)
            Text(text).manualBody()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Two-column definition list (term in headline, value in body) for short values.
private struct ValueList: View {
    let rows: [(String, String)]
    init(_ rows: [(String, String)]) { self.rows = rows.map { (L($0.0), L($0.1)) } }
    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.group, verticalSpacing: Space.related) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    Text(row.0).font(.headline)
                    Text(row.1).manualBody()
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct Steps: View {
    let items: [String]
    init(_ items: [String]) { self.items = items.map(L) }
    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { i, item in
            HStack(alignment: .firstTextBaseline, spacing: Space.related) {
                Text(verbatim: "\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
                    .frame(minWidth: 18, alignment: .trailing)
                Text(item).manualBody()
            }
        }
    }
}
