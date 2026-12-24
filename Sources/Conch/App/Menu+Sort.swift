import AppKit

extension AppDelegate {
    /// Adds the Sort Sessions By submenu, with the sidebar's current order checked.
    func addSortMenuItems(to menu: NSMenu) {
        let submenu = NSMenu(title: "Sort Sessions By")
        for sort in SidebarSort.allCases {
            let item = NSMenuItem(title: sort.title, action: #selector(SortMenuTarget.choose(_:)), keyEquivalent: "")
            item.target = SortMenuTarget.shared
            item.representedObject = sort.rawValue
            submenu.addItem(item)
        }
        let parent = NSMenuItem(title: "Sort Sessions By", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        menu.addItem(parent)
    }
}

/// Menu items hold their target weakly, so it lives on as a singleton.
@MainActor
final class SortMenuTarget: NSObject, NSMenuItemValidation {
    static let shared = SortMenuTarget()

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.state = sort(of: menuItem) == AppSettings.shared.sidebarSort ? .on : .off
        return true
    }

    @objc func choose(_ sender: NSMenuItem) {
        if let sort = sort(of: sender) { AppSettings.shared.sidebarSort = sort }
    }

    private func sort(of item: NSMenuItem) -> SidebarSort? {
        (item.representedObject as? String).flatMap(SidebarSort.init(rawValue:))
    }
}
