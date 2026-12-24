import AppKit

// Owner: catch up (feature/ai-catch-up).

extension SmokeTest {
    /// The screen excerpt and reply cleanup are pure and checked directly. Then two hidden shells: A rings the bell
    /// (waiting) and B keeps printing (working). Catch Up must list A then B with those states, the menu bar menu and
    /// the palette must offer it, and the sheet must open over the main window. Whether a summary comes back depends
    /// on Apple Intelligence, so the detail only reports it.
    func checkCatchUp(directory: String) async {
        let name = "24 catch up"
        let started = Date()
        let previous = store.activeSession
        var failures: [String] = []

        let rule = String(repeating: "─", count: 40)
        let reply = "⏺ Fixed the redirect in LoginView.swift and the tests pass."
        let claudeScreen = ["", reply, "", "\u{0}\u{0}", rule, "❯ ", rule, "  ⏵⏵ accept edits on · Opus 5.5"]
        if SessionSummaries.excerpt(from: claudeScreen) != reply {
            failures.append("Claude excerpt \(SessionSummaries.excerpt(from: claudeScreen).debugDescription)")
        }
        let shellScreen = SessionSummaries.excerpt(from: ["$ make", "", "error: 3 failed", "$ "])
        if shellScreen != "$ make\nerror: 3 failed\n$" { failures.append("shell excerpt \(shellScreen.debugDescription)") }
        let long = SessionSummaries.excerpt(from: (1...600).map { "line \($0) of a long build log" })
        if long.count > 3_000 || !long.hasSuffix("line 600 of a long build log") {
            failures.append("long excerpt \(long.count) characters ending \(String(long.suffix(30)).debugDescription)")
        }
        let cleaned = SessionSummaries.clean("\n- \"Ran the migrations and seeded the database.\"\nAlso more text")
        if cleaned != "Ran the migrations and seeded the database." { failures.append("clean \(cleaned.debugDescription)") }

        let a = store.newShell(in: directory)
        let b = store.newShell(in: directory)
        let front = store.newShell(in: directory)
        let mine = [a, b, front]
        for (session, label) in zip(mine, ["catchup-a", "catchup-b", "catchup-front"]) { store.rename(session, to: label) }
        func finish() {
            CatchUp.shared.dismiss()
            mine.forEach(store.close)
            if let previous, store.session(withID: previous.id) != nil { store.select(previous) }
            let model = SessionSummaries.shared.isAvailable ? "model available" : "model unavailable"
            let detail = failures.isEmpty ? "listed waiting then working, \(model)" : failures.joined(separator: "; ")
            record(name, failures.isEmpty, detail + String(format: " (%.1f s)", Date().timeIntervalSince(started)))
        }

        let prompted = await waitUntil(5) {
            mine.allSatisfy { !$0.bufferText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        guard prompted else {
            failures.append("shells did not start")
            return finish()
        }
        await pause(0.3)
        b.send(text: "for i in {1..40}; do echo tick$i; sleep 0.1; done\r")
        a.send(text: "printf '\\a'\r")
        let ready = await waitUntil(3) { a.attention.rank == Attention.needsInput(message: nil).rank && b.activity == .busy }
        guard ready else {
            failures.append("A attention \(a.attention), B activity \(b.activity)")
            return finish()
        }

        let rows = CatchUp.rows(store: store).filter { row in mine.contains { $0 === row.session } }
        let states = rows.map { row -> String in
            switch row.state {
            case .waiting: return "\(row.session.displayName) waiting"
            case .finished: return "\(row.session.displayName) finished"
            case .working: return "\(row.session.displayName) working"
            }
        }
        if states != ["catchup-a waiting", "catchup-b working"] { failures.append("rows \(states)") }

        let menu = NSMenu()
        AttentionStatusItem.populate(menu, store: store, target: .shared)
        if !menu.items.contains(where: { $0.title == "Catch Up…" }) { failures.append("no Catch Up… in the menu bar menu") }
        let palette = PaletteModel(mode: .commands, store: store, projects: [])
        if !palette.items.contains(where: { $0.id == "cmd:Catch Up" }) { failures.append("no Catch Up palette command") }

        if AppActions.mainWindow != nil {
            CatchUp.show(store: store)
            if !(await waitUntil(1) { CatchUp.shared.isShowing }) { failures.append("sheet did not open") }
            CatchUp.shared.dismiss()
        }
        finish()
    }
}
