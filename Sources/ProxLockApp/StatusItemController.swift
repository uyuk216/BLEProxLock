import AppKit
import Combine
import ProxCore

/// The menu bar item. The image changes only when the glyph state changes; the menu is rebuilt
/// from a fresh snapshot each time it opens (never while open), with plain NSMenuItems.
/// Menu order: (a) screen lock state, (b) whether auto-lock is running and why not, a detail line,
/// devices, place, warnings with their fix, actions.
final class StatusItemController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private var cancellable: AnyCancellable?

    init(model: AppModel) {
        self.model = model
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        statusItem.button?.setAccessibilityLabel("BLEProxLock")
        cancellable = Publishers.CombineLatest4(model.$warnings, model.$screenLocked, model.$rows, model.$placeMode)
            .map { AppModel.menuBarState(warnings: $0, screenLocked: $1, rows: $2, placeMode: $3).symbol }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] symbol in self?.setSymbol(symbol) }
    }

    private func setSymbol(_ symbol: String) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "BLEProxLock")
        image?.isTemplate = true
        statusItem.button?.image = image
        // The glyph alone cannot be read by VoiceOver: expose the current state as the button's value.
        statusItem.button?.setAccessibilityValue(autoLockStatus(model).text)
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        model.refreshFromLatestStatus()
        menu.removeAllItems()
        build(into: menu)
    }

    private func build(into menu: NSMenu) {
        let model = self.model
        // NSMenu greys out items without an action, which made the status hard to read.
        // Status lines therefore open the relevant settings.
        menu.addItem(item(model.screenLocked ? L("画面: ロック中") : L("画面: ロック解除中"),
                          symbol: model.screenLocked ? "lock.fill" : "lock.open", opensSettings: true) { model.openSettings(tab: .general) })
        let auto = autoLockStatus(model)
        menu.addItem(item(auto.text, symbol: auto.symbol, opensSettings: true) { model.openSettings(tab: .places) })
        if let detail = menuDetail(model) {
            menu.addItem(textItem(detail))
        }

        let rows = model.rows
        if !rows.isEmpty {
            menu.addItem(.separator())
            menu.addItem(textItem(L("端末")))
            for row in rows {
                let it = item(deviceLine(row), symbol: presenceSymbol(row),
                              accessibility: deviceAccessibilityLine(row), opensSettings: true) { model.openSettings(tab: .devices) }
                menu.addItem(it)
            }
        }

        menu.addItem(item(Lf("場所: %@(%@)", model.placeName, modeText(model.placeMode)), symbol: "house", opensSettings: true) {
            model.openSettings(tab: .places)
        })

        if !model.warnings.isEmpty {
            menu.addItem(.separator())
            for w in model.warnings {
                menu.addItem(item(w.text, symbol: "exclamationmark.triangle") { if let fix = w.fix { model.perform(fix) } })
                if let fix = w.fix {
                    menu.addItem(item(w.fixLabel) { model.perform(fix) })
                } else {
                    menu.addItem(textItem(w.fixLabel))
                }
            }
        }

        menu.addItem(.separator())
        // The single primary action of the menu.
        menu.addItem(item(L("今すぐロック")) { model.lockNow() })
        if !rows.isEmpty {
            let sub = NSMenu()
            sub.autoenablesItems = false
            for row in rows {
                let id = row.id
                let it = item(row.name) { model.toggleIgnoreNow(id) }
                it.state = row.isIgnoredNow ? .on : .off
                sub.addItem(it)
            }
            let parent = NSMenuItem(title: L("一時的に判定から外す"), action: nil, keyEquivalent: "")
            parent.submenu = sub
            menu.addItem(parent)
        }
        menu.addItem(.separator())
        menu.addItem(item(L("設定…"), key: ",") { model.openSettings() })
        menu.addItem(item(L("説明書…")) { model.openSettings(tab: .manual) })
        menu.addItem(item(L("アップデートを確認…")) { model.updater.checkNow() })
        menu.addItem(.separator())
        menu.addItem(item(L("BLEProxLock を終了"), key: "q") { NSApplication.shared.terminate(nil) })
    }

    // MARK: - Items

    /// An enabled item that runs `handler`. The closure lives on a small target object held by the
    /// item, so it is released together with the item when the menu is rebuilt.
    private func item(_ title: String, symbol: String? = nil, key: String = "", accessibility: String? = nil, opensSettings: Bool = false,
                      handler: @escaping () -> Void) -> NSMenuItem {
        let target = MenuAction(handler)
        let it = NSMenuItem(title: title, action: #selector(MenuAction.run(_:)), keyEquivalent: key)
        it.target = target
        it.representedObject = target
        it.isEnabled = true
        if let symbol {
            it.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        if let accessibility { it.setAccessibilityLabel(accessibility) }
        if opensSettings { it.setAccessibilityHelp(L("クリックすると該当する設定を開きます")) }
        return it
    }

    /// Informational line without an action (greyed by NSMenu, as before).
    private func textItem(_ title: String) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.isEnabled = false
        return it
    }
}

private final class MenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run(_ sender: Any?) { handler() }
}
