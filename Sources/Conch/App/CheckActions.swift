import AppKit

// Owner: checks builder (feature/checks).

/// Check actions shared by the Checks window, the sidebar section and the palette.
@MainActor
enum CheckActions {
    private static var library: CheckLibrary { CheckLibrary.shared }
    private static var store: SessionStore { SessionStore.shared }

    /// Creates a check from `template` in the checks folder and shows it. New checks start turned off.
    static func newCheck(_ template: CheckTemplate) {
        let folder = CheckLibrary.folder(for: AppSettings.shared)
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let path = try CheckIndex.create(in: folder, template: template, workingFolder: AppSettings.shared.defaultDirectory)
            library.reload()
            ChecksWindowController.shared.present(selecting: (path as NSString).lastPathComponent)
        } catch {
            AppActions.showError("Could Not Create the Check", detail: error.localizedDescription)
        }
    }

    /// Writes the edited files. The library reload that follows rewrites the launchd job when the schedule changed.
    @discardableResult
    static func save(_ draft: CheckDraft, to check: CheckInfo) -> Bool {
        do {
            try CheckIndex.save(config: draft.config, prompt: draft.prompt, before: draft.before, after: draft.after, to: check)
            library.reload()
            return true
        } catch {
            AppActions.showError("Could Not Save \(check.name)", detail: error.localizedDescription)
            return false
        }
    }

    static func setEnabled(_ check: CheckInfo, _ enabled: Bool) {
        var config = check.config
        config.enabled = enabled
        do {
            try CheckIndex.write(config: config, to: check.path)
            library.reload()
        } catch {
            AppActions.showError("Could Not Save \(check.name)", detail: error.localizedDescription)
        }
    }

    /// Starts a run in the background, skipping the schedule's gates.
    static func runNow(_ check: CheckInfo) {
        Task.detached(priority: .userInitiated) {
            let error = CheckScheduler.runNow(check)
            await MainActor.run {
                if let error { AppActions.showError("Could Not Start \(check.name)", detail: error) }
                library.reload()
            }
        }
    }

    /// The runner in a new terminal: before.sh, then claude interactively with the check's prompt, then after.sh.
    /// The run is recorded like any other, so it shows in the run list.
    static func testInTerminal(_ check: CheckInfo) {
        guard ensureRunner() else { return }
        ModuleActions.startCommandSession(CheckScheduler.terminalCommand(for: check),
                                          in: check.config.expandedFolder, name: "Test \(check.name)")
    }

    /// A Claude session in the check's folder, primed to change the check with you.
    static func editWithClaude(_ check: CheckInfo) {
        AppActions.showMainWindow()
        var spec = store.newClaudeSpec(in: check.path)
        spec.claude?.initialPrompt = editPrompt(for: check)
        store.newSession(spec, customName: "Edit \(check.name)")
    }

    static func editPrompt(for check: CheckInfo) -> String {
        """
        This folder is a Conch check called "\(check.name)": a Claude Code prompt that runs on a schedule through \
        launchd, even while Conch is closed. \((check.promptPath as NSString).lastPathComponent) is the prompt each \
        run gets, with {{TODAY}}, {{NOW}}, {{LAST_RUN}} and {{CHECK_DIR}} filled in. check.json holds the name, \
        schedule and options (schedule.frequency is minutes, hourly, daily, weekdays or weekly, with everyMinutes, \
        minute, hour and weekday 0 to 6 from Sunday; folder is where Claude runs; notify is never, failures or \
        replies, and a reply of just NOTHING stays quiet). before.sh and after.sh, when present, are shell steps \
        that run in that folder before Claude starts and after it ends. runs/ has each run's record, log and reply. \
        Conch picks up changes to these files by itself. Have a look, then ask me what I want to change.
        """
    }

    /// Resumes the run's conversation in a Conch session, in the folder the transcript recorded.
    static func openInConch(_ run: CheckRun, of check: CheckInfo) {
        guard let id = run.sessionID, let target = LaunchCommand.resumeTarget(in: id.uuidString) else {
            AppActions.showError("Nothing to Open",
                                 detail: "This run left no Claude conversation behind. Its log says what happened.")
            return
        }
        AppActions.showMainWindow()
        store.resumeClaude(sessionID: target.sessionID, in: target.directory ?? check.config.expandedFolder)
    }

    /// A running run's log follows along in a terminal. A finished one opens in the default app for .log files.
    static func showLog(_ run: CheckRun, of check: CheckInfo) {
        guard FileManager.default.fileExists(atPath: run.logPath) else {
            AppActions.showError("No Log", detail: "\(run.logPath.abbreviatingHome) is missing.")
            return
        }
        if run.status == .running {
            ModuleActions.startCommandSession("tail -n 200 -f " + LaunchCommand.shellQuote(run.logPath),
                                              in: check.path, name: "\(check.name) log")
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: run.logPath))
        }
    }

    static func reveal(_ check: CheckInfo) {
        AppActions.revealInFinder(check.path)
    }

    static func openFolder(_ check: CheckInfo) {
        AppActions.newAssistant(in: check.config.expandedFolder)
    }

    /// Removes the launchd job and moves the check's folder to the Trash.
    static func confirmDelete(_ check: CheckInfo) {
        let alert = NSAlert()
        alert.messageText = "Delete \(check.name)?"
        alert.informativeText = "Its schedule stops, and \(check.path.abbreviatingHome) moves to the Trash with its "
            + "prompt and run history."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        present(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                await Task.detached(priority: .userInitiated) { CheckScheduler.remove(slug: check.slug) }.value
                do {
                    _ = try await NSWorkspace.shared.recycle([URL(fileURLWithPath: check.path)])
                } catch {
                    AppActions.showError("Could Not Delete \(check.name)", detail: error.localizedDescription)
                }
                library.reload()
            }
        }
    }

    /// Test in Terminal can come before the first sync wrote the runner.
    private static func ensureRunner() -> Bool {
        if FileManager.default.fileExists(atPath: CheckScheduler.runnerPath) { return true }
        let problems = CheckScheduler.sync(library.checks, verifyLoaded: false)
        if FileManager.default.fileExists(atPath: CheckScheduler.runnerPath) { return true }
        AppActions.showError("Runner Missing", detail: problems.first ?? "Could not write the check runner.")
        return false
    }

    /// As a sheet on the Checks window when it is showing, else app-modal.
    private static func present(_ alert: NSAlert, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        guard let window = ChecksWindowController.shared.window, window.isVisible, window.attachedSheet == nil else {
            completion(alert.runModal())
            return
        }
        alert.beginSheetModal(for: window, completionHandler: completion)
    }
}

/// The editable copy of a check the detail view works on.
struct CheckDraft: Equatable {
    var config: CheckConfig
    var prompt: String
    var before: String
    var after: String

    init(_ check: CheckInfo) {
        config = check.config
        prompt = check.prompt
        before = check.before
        after = check.after
    }
}
