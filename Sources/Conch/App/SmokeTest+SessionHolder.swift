import AppKit

// Owner: session holder (feature/session-holder).

extension SmokeTest {
    /// Keep sessions running, end to end with the real ConchHolder next to the test binary. A held shell sets a
    /// variable and runs `sleep` (process info must see through the holder). Its pane then detaches the way quit
    /// does, and a fresh pane with the same id must attach to the same shell, replay its output and still have the
    /// variable. Closing that pane must end the program. A detached session nobody reopens must be ended by
    /// stopOrphanedHolders. The other checks run with the setting off, since they look at the pane's own pty.
    func checkSessionHolder(directory: String) async {
        let name = "25 session holder"
        let started = Date()
        let previous = store.activeSession
        var failures: [String] = []
        var cleanup: [UUID] = []
        store.settings.keepSessionsRunning = true
        func finish() {
            store.settings.keepSessionsRunning = false
            cleanup.forEach(SessionHolder.stop)
            if let previous, store.session(withID: previous.id) != nil { store.select(previous) }
            let detail = failures.isEmpty
                ? "detached, reattached to the same shell with its output, closed, and an orphan was ended"
                : failures.joined(separator: "; ")
            record(name, failures.isEmpty, detail + String(format: " (%.1f s)", Date().timeIntervalSince(started)))
        }
        guard SessionHolder.isAvailable else {
            failures.append("ConchHolder not found next to \(Bundle.main.executablePath ?? "the binary") or unsafe folder")
            return finish()
        }

        let first = store.newShell(in: directory)
        cleanup.append(first.id)
        guard first.isHeld else {
            failures.append("new shell is not held")
            return finish()
        }
        let prompted = await waitUntil(5) { !first.bufferText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard prompted else {
            failures.append("held shell did not start")
            return finish()
        }
        await pause(0.3)
        first.send(text: "export CONCH_HOLD=kept25; echo hold-$((20+5))\r")
        guard await waitUntil(3, { first.bufferText().contains("hold-25") }) else {
            failures.append("held shell did not run the command")
            return finish()
        }
        guard let program = SessionHolder.programPid(first.id) else {
            failures.append("no program pid from the holder")
            return finish()
        }

        first.send(text: "sleep 30\r")
        let sawSleep = await waitUntil(3) {
            first.refreshProcessInfo()
            return first.foregroundProcess == "sleep" && first.hasRunningChild
        }
        if !sawSleep { failures.append("foreground process \(first.foregroundProcess ?? "none") through the holder") }
        first.send(text: "\u{3}")
        _ = await waitUntil(2) {
            first.refreshProcessInfo()
            return first.foregroundProcess == nil
        }

        // Quit, for this one session: the pane ends, the program does not.
        first.terminate(endingProgram: false)
        store.close(first)
        await pause(0.5)
        if kill(program, 0) != 0 { failures.append("program ended when its pane detached") }
        if !SessionHolder.isRunning(first.id) { failures.append("holder gone after detach") }

        let second = TerminalSession(id: first.id, spec: first.spec, restoring: true)
        second.usesHolder = true
        second.start()
        if !second.reattached { failures.append("second pane did not reattach") }
        if !(await waitUntil(3) { second.bufferText().contains("hold-25") }) { failures.append("no replay after reattach") }
        await pause(0.6)
        second.send(text: "echo again-$CONCH_HOLD\r")
        if !(await waitUntil(3) { second.bufferText().contains("again-kept25") }) {
            failures.append("reattached shell lost its variable: \(String(second.bufferText().suffix(120)).debugDescription)")
        }
        if SessionHolder.programPid(second.id) != program { failures.append("reattached to a different program") }

        second.terminate()
        if !(await waitUntil(4) { kill(program, 0) != 0 }) { failures.append("closing the pane left the program running") }
        if !(await waitUntil(2) { !SessionHolder.isRunning(second.id) }) { failures.append("holder still listening after close") }

        let orphan = store.newShell(in: directory)
        cleanup.append(orphan.id)
        _ = await waitUntil(5) { SessionHolder.programPid(orphan.id) != nil }
        let orphanProgram = SessionHolder.programPid(orphan.id)
        orphan.terminate(endingProgram: false)
        store.close(orphan)
        await pause(0.3)
        store.stopOrphanedHolders()
        if let orphanProgram, !(await waitUntil(4) { kill(orphanProgram, 0) != 0 }) {
            failures.append("stopOrphanedHolders left an orphan running")
        } else if orphanProgram == nil {
            failures.append("orphan never started")
        }
        finish()
    }
}
