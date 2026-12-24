import SwiftUI

// Owner: checks builder (feature/checks).

extension PaletteModel {
    /// Command palette items: the Checks window, New Check, then "Run <name> Now" for each check.
    func checkCommands() -> [PaletteItem] {
        var items = [
            PaletteItem(id: "cmd:Checks", symbol: "checklist", title: "Checks", hint: "⇧⌘K",
                        primary: { ChecksWindowController.shared.present() }),
            PaletteItem(id: "cmd:NewCheck", symbol: "plus", title: "New Check",
                        detail: "A Claude prompt that runs on a schedule",
                        primary: { CheckActions.newCheck(.blank) }),
        ]
        items += CheckLibrary.shared.checks.map { check in
            PaletteItem(id: "check-run:\(check.id)", symbol: "play.fill", title: "Run \(check.name) Now",
                        detail: CheckText.status(of: check), hint: "⌘↩ Show",
                        primary: { CheckActions.runNow(check) },
                        secondary: { ChecksWindowController.shared.present(selecting: check.id) })
        }
        return items
    }

    /// Quick Open items for checks whose name matches `q`, after folders, projects and modules. Only while typing.
    func checkItems(query q: String) -> [PaletteItem] {
        guard !q.isEmpty else { return [] }
        var hits: [(score: Int, order: Int, item: PaletteItem)] = []
        for (order, check) in CheckLibrary.shared.checks.enumerated() {
            guard let match = FuzzyMatcher.match(q, in: check.name) else { continue }
            let id = check.id
            var item = PaletteItem(id: "check:\(id)", symbol: "checklist", title: "\(check.name) check",
                                   detail: CheckText.status(of: check), hint: "↩ Show  ⌘↩ Run Now",
                                   primary: { ChecksWindowController.shared.present(selecting: id) },
                                   secondary: { CheckActions.runNow(check) })
            item.titleMatches = match.positions
            hits.append((match.score, order, item))
        }
        return Self.ranked(hits)
    }
}
