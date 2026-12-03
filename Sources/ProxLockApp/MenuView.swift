import Foundation
import ProxCore

// Text and symbol helpers for the status menu (StatusItemController).
// NSMenu drops colors, so state is always carried by an SF Symbol plus words, never by color.

struct MenuStatus { let text: String; let symbol: String }

/// "Is auto-lock running?" — 稼働中, or 停止中 with the one reason that stops it.
func autoLockStatus(_ model: AppModel) -> MenuStatus {
    if model.rows.isEmpty {
        return MenuStatus(text: L("自動ロック: 停止中 — 端末未登録"), symbol: "iphone.slash")
    }
    if model.warnings.contains(.bluetooth) {
        return MenuStatus(text: L("自動ロック: 停止中 — 権限不足"), symbol: "exclamationmark.triangle")
    }
    if model.placeMode == .suspended {
        let unnamed = model.placeName == L("不明") || model.placeName == L("未登録の場所")
        let text = unnamed ? L("自動ロック: 停止中 — この場所にいるため")
                           : Lf("自動ロック: 停止中 — 「%@」にいるため", model.placeName)
        return MenuStatus(text: text, symbol: "pause.circle")
    }
    if !model.autoLockActive {
        return MenuStatus(text: L("自動ロック: 停止中 — 一時的に判定から外し中"), symbol: "pause.circle")
    }
    if !model.screenLocked, model.manualPauseRemaining() != nil {
        return MenuStatus(text: L("自動ロック: 一時停止中"), symbol: "pause.circle")
    }
    return MenuStatus(text: L("自動ロック: 稼働中"), symbol: "iphone.radiowaves.left.and.right")
}

/// What happens next, only while auto-lock is running.
func menuDetail(_ model: AppModel) -> String? {
    guard model.autoLockActive, !model.warnings.contains(.bluetooth) else { return nil }
    let pauseOnly = model.settings.awayAction == .pauseOnly
    if !model.screenLocked, let left = model.manualPauseRemaining() {
        return Lf("手動で解除したため、あと %ld 秒は自動ロックしません", left)
    }
    if model.screenLocked {
        if model.settings.nearAction == .playOnly { return nil }
        return model.passwordRegistered ? L("端末が近づくと解除します") : L("パスワード未登録のため自動解除しません")
    }
    if model.anyAway {
        return pauseOnly ? L("端末が離れています — メディアを止めます") : L("端末が離れています — ロックします")
    }
    let active = model.rows.filter { !$0.isIgnoredNow && $0.role != .ignored }
    let near = active.filter { $0.presence == .near }
    if near.isEmpty { return L("端末の電波を待っています") }
    let who = near.count == 1 ? near[0].name : L("登録した端末")
    return pauseOnly ? Lf("%@ は近くにあります — 離れるとメディアを止めます", who)
                     : Lf("%@ は近くにあります — 離れるとロックします", who)
}

/// VoiceOver: "iPhone Air、近い、-42 dBm".
func deviceAccessibilityLine(_ row: DeviceRow) -> String {
    var s = Lf("%@、%@、%@", row.name, row.presenceText, row.rssiText)
    if row.isIgnoredNow { s += L(" · 判定から外し中") }
    else if row.role == .ignored { s += L(" · 役割: 無視") }
    return s
}

func deviceLine(_ row: DeviceRow) -> String {
    var s = Lf("%@ — %@(%@)", row.name, row.presenceText, row.rssiText)
    if row.isIgnoredNow { s += L(" · 判定から外し中") }
    else if row.role == .ignored { s += L(" · 役割: 無視") }
    return s
}

func presenceSymbol(_ row: DeviceRow) -> String {
    if row.isIgnoredNow || row.role == .ignored { return "minus.circle" }
    switch row.presence {
    case .near: return "checkmark.circle"
    case .away: return "arrow.up.right.circle"
    case .unknown: return "questionmark.circle"
    }
}

func modeText(_ m: PlaceMode) -> String {
    switch m {
    case .suspended: return L("自動ロックしない")
    case .normal: return L("自動ロックする")
    case .strict: return L("早めにロック")
    }
}
