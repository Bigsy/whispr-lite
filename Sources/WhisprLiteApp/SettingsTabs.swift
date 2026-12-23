import AppKit
import Combine

/// The settings page shown, shared by the window's toolbar tabs and the SwiftUI pages.
@MainActor final class SettingsTabs: NSObject, ObservableObject, NSToolbarDelegate {
    @Published private(set) var page: SettingsPage
    let toolbar = NSToolbar(identifier: "WhisprLiteSettings")

    init(page: SettingsPage = .general) {
        self.page = page
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        show(page)
    }

    func show(_ page: SettingsPage) {
        self.page = page
        toolbar.selectedItemIdentifier = page.itemIdentifier
    }

    func attach(to window: NSWindow) {
        window.toolbar = toolbar
        window.toolbarStyle = .preference
    }

    @objc private func select(_ sender: NSToolbarItem) {
        if let page = SettingsPage(rawValue: sender.itemIdentifier.rawValue) { show(page) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { SettingsPage.allCases.map(\.itemIdentifier) }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { SettingsPage.allCases.map(\.itemIdentifier) }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { SettingsPage.allCases.map(\.itemIdentifier) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let page = SettingsPage(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = page.rawValue
        item.image = NSImage(systemSymbolName: page.symbolName, accessibilityDescription: page.rawValue)
        item.target = self
        item.action = #selector(select)
        return item
    }
}

private extension SettingsPage {
    var itemIdentifier: NSToolbarItem.Identifier { .init(rawValue) }
    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .cleanup: "text.badge.checkmark"
        case .advanced: "slider.horizontal.3"
        }
    }
}
