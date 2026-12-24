import SwiftUI

extension PaletteModel {
    /// One command per sidebar order, the current one marked.
    func sortCommands() -> [PaletteItem] {
        let settings = store.settings
        return SidebarSort.allCases.map { sort in
            PaletteItem(id: "cmd:Sort Sessions by \(sort.title)", symbol: "arrow.up.arrow.down",
                        title: "Sort Sessions by \(sort.title)",
                        detail: settings.sidebarSort == sort ? "Current" : nil,
                        primary: { settings.sidebarSort = sort })
        }
    }
}
