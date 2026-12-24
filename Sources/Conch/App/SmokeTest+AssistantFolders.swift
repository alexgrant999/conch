import AppKit

extension SmokeTest {
    func checkAssistantFolders(directory: String) async {
        let settings = store.settings
        let previous = (settings.defaultAssistant, settings.customAssistantCommand, settings.ollamaModel)
        let original = Set(store.allSessions.map(\.id))
        let selected = store.activeSession
        defer {
            store.allSessions.filter { !original.contains($0.id) }.forEach(store.close)
            if let selected { store.select(selected) }
            (settings.defaultAssistant, settings.customAssistantCommand, settings.ollamaModel) = previous
        }

        // Exercise the same open event as a Dock drop, using a local command that prints its physical cwd.
        settings.defaultAssistant = .custom
        settings.customAssistantCommand = "echo CONCH_FOLDER && pwd -P"
        let folder = URL(fileURLWithPath: directory).appendingPathComponent("Folder with spaces")
        let file = folder.appendingPathComponent("ordinary.txt")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: file)
        } catch {
            record("22 open assistant folder", false, error.localizedDescription)
            return
        }
        AppDelegate.shared.application(NSApp, open: [file, folder.appendingPathComponent("missing"), folder])
        guard let opened = store.activeSession, opened.spec.kind == .custom,
              store.allSessions.count == original.count + 1 else {
            record("22 open assistant folder", false, "expected one custom session for the folder")
            return
        }
        let physical = ProcessInspector.physicalPath(folder.path) ?? folder.path
        let correctDirectory = await waitUntil(5) {
            let text = opened.bufferText()
            return text.contains("CONCH_FOLDER") && text.contains(physical)
        }
        AppActions.newAssistant(split: true)
        let split = store.selectedGroup?.sessions
        record("22 open assistant folder", correctDirectory && split?.count == 2 && split?.last?.spec == opened.spec,
               "custom CLI in selected folder, with a matching split")

        settings.ollamaModel = "example:7b"
        guard let local = store.assistantSpec(.codexOllama, in: directory),
              let aider = store.assistantSpec(.aider, in: directory) else {
            record("23 local assistant restore", false, "local session configuration missing")
            return
        }
        let layout = LayoutPane.saving(local, customName: nil, liveDirectory: directory)
        let layoutSpec = layout?.openingSpec(fallbackDirectory: directory)
        let codexOK = LaunchCommand.codexArgv(for: local) == ["codex", "--oss", "--local-provider", "ollama", "--model=example:7b"]
            && layoutSpec == local
        let id = UUID()
        let new = LaunchCommand.agentArgv(for: aider, sessionID: id, displayName: "", restoring: false) ?? []
        let restored = LaunchCommand.agentArgv(for: aider, sessionID: id, displayName: "", restoring: true) ?? []
        let other = LaunchCommand.agentArgv(for: aider, sessionID: UUID(), displayName: "", restoring: false)
        let aiderOK = new.prefix(3) == ["aider", "--model", "ollama_chat/example:7b"]
            && new.contains { $0.contains(id.uuidString.lowercased()) }
            && restored == new + ["--restore-chat-history"] && other != new
        record("23 local assistant restore", codexOK && aiderOK, "Codex layout settings and Aider per-pane history")
    }

    /// An assistant whose program is missing says what to install, not the shell's "command not found", and the
    /// pane is still a working shell.
    func checkMissingAssistant(directory: String) async {
        var failures: [String] = []
        let names: [(String, String?)] = [("opencode", "opencode"), ("goose session", "goose"),
                                          ("FOO=1 goose", nil), ("'goose' session", nil), ("  ", nil)]
        for (command, expected) in names where LaunchCommand.programName(of: command) != expected {
            failures.append("programName(of: \(command)) is \(LaunchCommand.programName(of: command) ?? "nil")")
        }
        let aider = LaunchSpec(kind: .aider, cwd: directory, aiderModel: "example:7b")
        let script = LaunchCommand.plan(for: aider, sessionID: UUID(), displayName: "Smoke", startDirectory: directory,
                                        restoring: false).args.last ?? ""
        if !script.contains("type aider >/dev/null 2>&1 || printf") || !script.contains("type aider >/dev/null 2>&1 && aider ") {
            failures.append("aider launch is not guarded: \(script)")
        }

        let session = store.newSession(LaunchSpec(kind: .custom, cwd: directory, command: "conch-smoke-missing-cli --flag"))
        defer { store.close(session) }
        let explained = await waitUntil(8) {
            session.bufferText().contains("Conch could not find the conch-smoke-missing-cli command")
        }
        if !explained { failures.append("no missing CLI message, buffer tail: \(tail(session.bufferText()))") }
        await pause(0.3)
        session.send(text: "echo CONCH_ALIVE_$((40+2))\r")
        if await !waitUntil(8, { session.bufferText().contains("CONCH_ALIVE_42") }) {
            failures.append("no working shell after the message, buffer tail: \(tail(session.bufferText()))")
        }
        if session.bufferText().contains("command not found") {
            failures.append("the shell still printed command not found")
        }

        record("23b missing assistant CLI", failures.isEmpty,
               failures.isEmpty ? "a missing custom CLI printed what to install and left a working shell"
                                : failures.joined(separator: "; "))
    }
}
