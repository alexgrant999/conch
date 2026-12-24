import Foundation

extension SmokeTest {
    /// Smoke check 28. Two shells in project sort-alpha (a1 named sort-z, a2 named sort-y) and two in sort-beta (b1,
    /// then b2, which stays selected), put through each sidebar order. Leaves the order, the clock and the Older
    /// setting as it found them.
    func checkSidebarSort(directory: String) async {
        let name = "28 sidebar sort"
        let started = Date()
        var failures: [String] = []
        let previous = store.activeSession
        let settings = store.settings
        let originalSort = settings.sidebarSort
        let originalHours = settings.olderAfterHours
        var offset: TimeInterval = 0
        store.now = { Date().addingTimeInterval(offset) }
        settings.olderAfterHours = 0

        let alpha = (directory as NSString).appendingPathComponent("sort-alpha")
        let beta = (directory as NSString).appendingPathComponent("sort-beta")
        for folder in [alpha, beta] {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        let a1 = store.newShell(in: alpha), a2 = store.newShell(in: alpha)
        let b1 = store.newShell(in: beta), b2 = store.newShell(in: beta)
        var created = [a1, a2, b1, b2]
        for (session, label) in zip(created, ["sort-z", "sort-y", "sort-b1", "sort-b2"]) {
            store.rename(session, to: label)
        }

        func finish() {
            created.forEach(store.close)
            store.now = { Date() }
            settings.olderAfterHours = originalHours
            settings.sidebarSort = originalSort
            store.refreshOlder()
            if let previous, store.session(withID: previous.id) != nil { store.select(previous) }
            let time = String(format: " (%.1f s)", Date().timeIntervalSince(started))
            record(name, failures.isEmpty,
                   (failures.isEmpty ? "opened, name, attention with held place and idle assistants, recent" : failures.joined(separator: "; ")) + time)
        }
        /// The four rows as the sidebar draws them, which must also be the order of `groups`.
        func expect(_ step: String, _ expected: [String]) {
            let visual = store.sections.flatMap(\.groups) + store.olderGroups
            let rows = visual.flatMap(\.sessions).filter { session in created.contains { $0 === session } }.map(\.displayName)
            if rows != expected { failures.append("\(step): \(rows), expected \(expected)") }
            if visual.map(\.id) != store.groups.map(\.id) { failures.append("\(step): groups are not in sidebar order") }
        }
        /// The store sorts one main queue turn after a setting or a session's attention changes.
        func settle() async {
            await pause(0.1)
            store.refreshOlder()
        }

        let prompted = await waitUntil(6) {
            created.allSatisfy { !$0.bufferText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        guard prompted else {
            failures.append("shells did not start")
            return finish()
        }
        await pause(1)

        expect("opened", ["sort-z", "sort-y", "sort-b1", "sort-b2"])

        settings.sidebarSort = .name
        await settle()
        expect("name", ["sort-y", "sort-z", "sort-b1", "sort-b2"])

        // b1 rings the bell while hidden. Its project comes first, and the rest keep the order they were opened in.
        settings.sidebarSort = .attention
        for session in created { session.clearAttention() }
        await settle()
        expect("attention, nothing waiting", ["sort-z", "sort-y", "sort-b1", "sort-b2"])
        b1.send(text: "printf '\\a'\r")
        guard await waitUntil(3, { b1.attention.rank == Attention.needsInput(message: nil).rank }) else {
            failures.append("b1 bell gave attention \(b1.attention)")
            return finish()
        }
        await settle()
        expect("attention, b1 waiting", ["sort-b1", "sort-b2", "sort-z", "sort-y"])

        // Selected and seen, it keeps its place until the selection moves on. Seen is cleared by hand, because a
        // background smoke run never shows the selected group.
        store.select(b1)
        b1.clearAttention()
        await settle()
        expect("attention, b1 selected and seen", ["sort-b1", "sort-b2", "sort-z", "sort-y"])
        store.select(b2)
        await settle()
        expect("attention, selection moved on", ["sort-z", "sort-y", "sort-b1", "sort-b2"])

        // An assistant idle at its prompt comes before plain shells and anything working. A custom CLI stands in.
        var waitSpec = LaunchSpec.shell(beta)
        waitSpec.kind = .custom
        waitSpec.command = "cat"
        let wait = store.newSession(waitSpec, customName: "sort-wait", select: false)
        created.append(wait)
        guard await waitUntil(8, { wait.activity == .idle }) else {
            failures.append("the custom CLI stayed \(wait.activity)")
            return finish()
        }
        await settle()
        expect("attention, idle assistant", ["sort-wait", "sort-b1", "sort-b2", "sort-z", "sort-y"])
        store.close(wait)

        // Ten minutes on only a2 is typed into. It and the selected b2 count as in use now, each leading its project.
        settings.sidebarSort = .recent
        offset = 600
        a2.send(text: "\r")
        await settle()
        expect("recent", ["sort-y", "sort-z", "sort-b2", "sort-b1"])

        finish()
    }
}
