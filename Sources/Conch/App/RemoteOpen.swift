import AppKit

/// `Conch new <folder>`: asks the running Conch for a new Claude session. A session controlled from the Claude
/// app runs it to start more sessions on this Mac, which is how new sessions are opened from a phone.
struct OpenRequest: Codable, Equatable {
    var directory: String
    var name: String?
    var prompt: String?
    /// The sender's state file. A Conch on other state (a test run) ignores the request.
    var statePath: String
}

enum RemoteOpen {
    static let notification = Notification.Name("com.alexgrant.conch.open")
    /// Carries the request to a Conch that `Conch new` had to launch first.
    static let launchFlag = "--open-request"
    /// Set in every pane to this executable, so a session can find the command wherever the app is installed.
    static let cliVariable = "CONCH_CLI"
    static let launcherName = "Phone Launcher"
    private static let launcherMarker = "You are the Conch launcher session"

    static let usage = """
        Usage: Conch new <folder> [--name <name>] [--prompt <first message>]
        Opens a Claude session in the running Conch with Remote Control on, so it also appears in the Claude app.
        """

    struct UsageError: Error, Equatable {
        var message: String
    }

    // MARK: - Command line

    /// The request for the arguments after the executable, nil when they are not a `new` command.
    static func parse(_ arguments: [String], workingDirectory: String) -> Result<OpenRequest, UsageError>? {
        guard arguments.first == "new" else { return nil }
        var folder: String?
        var name: String?
        var prompt: String?
        var rest = arguments.dropFirst()
        while let argument = rest.popFirst() {
            switch argument {
            case "-h", "--help":
                return .failure(UsageError(message: usage))
            case "--name", "--prompt":
                guard let value = rest.popFirst() else { return .failure(UsageError(message: "\(argument) needs a value.\n\(usage)")) }
                if argument == "--name" { name = value } else { prompt = value }
            default:
                guard folder == nil, !argument.hasPrefix("-") else {
                    return .failure(UsageError(message: "Unexpected argument \(argument).\n\(usage)"))
                }
                folder = argument
            }
        }
        guard let folder else { return .failure(UsageError(message: usage)) }
        let expanded = folder.expandingTilde
        let absolute = expanded.hasPrefix("/") ? expanded : (workingDirectory as NSString).appendingPathComponent(expanded)
        let directory = (absolute as NSString).standardizingPath
        guard isDirectory(directory) else { return .failure(UsageError(message: "\(directory) is not a folder.")) }
        return .success(OpenRequest(directory: directory, name: name?.trimmedOrNil, prompt: prompt?.trimmedOrNil,
                                    statePath: Persistence.stateURL.path))
    }

    /// Called before the app starts. Returns for anything but a `new` command, which it handles and exits.
    static func runCommandLine() {
        guard let parsed = parse(Array(CommandLine.arguments.dropFirst()),
                                 workingDirectory: FileManager.default.currentDirectoryPath) else { return }
        let request: OpenRequest
        switch parsed {
        case .success(let value): request = value
        case .failure(let error):
            FileHandle.standardError.write(Data((error.message + "\n").utf8))
            exit(64)
        }
        guard let json = encode(request) else { exit(70) }

        if instanceIsRunning() {
            DistributedNotificationCenter.default().postNotificationName(notification, object: json, userInfo: nil,
                                                                         deliverImmediately: true)
        } else if let failure = launchApp(with: json) {
            FileHandle.standardError.write(Data((failure + "\n").utf8))
            exit(1)
        }
        let name = request.name ?? request.directory.lastPathComponentOrSelf
        print("Opened a Claude session in \(request.directory). It appears in the Claude app as \"\(name)\".")
        exit(0)
    }

    /// A running Conch holds the lock next to the state file (`Persistence.acquireInstanceLock`).
    private static func instanceIsRunning() -> Bool {
        let fd = Darwin.open(Persistence.stateURL.appendingPathExtension("lock").path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return true }
        flock(fd, LOCK_UN)
        return false
    }

    /// Starts the app through Launch Services, so it is not a child of the session that asked. Returns the
    /// failure, nil when it started.
    private static func launchApp(with json: String) -> String? {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return "Conch is not running. Start it and try again." }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = [launchFlag, json]
        configuration.activates = false
        if ConchInfo.isIsolated { configuration.environment = ["CONCH_STATE_PATH": Persistence.stateURL.path] }
        let done = DispatchSemaphore(value: 0)
        var failure: String?
        NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { _, error in
            failure = error.map { "Could not start Conch: \($0.localizedDescription)" }
            done.signal()
        }
        done.wait()
        return failure
    }

    // MARK: - In the app

    /// Listens for `Conch new`, and opens the request this instance was launched with.
    @MainActor
    static func start(store: SessionStore) {
        DistributedNotificationCenter.default().addObserver(forName: notification, object: nil, queue: .main) { note in
            guard let request = (note.object as? String).flatMap(decode) else { return }
            MainActor.assumeIsolated { _ = open(request, in: SessionStore.shared) }
        }
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: launchFlag), index + 1 < arguments.count,
           let request = decode(arguments[index + 1]) {
            open(request, in: store)
        }
    }

    /// Remote Control is on whatever the setting says: the session was asked for from somewhere else. It takes
    /// the selection only when nothing is open, so a request never moves the pane in use. A folder inside the
    /// project folders is marked trusted first, so Claude's trust question cannot hold the session back.
    @MainActor @discardableResult
    static func open(_ request: OpenRequest, in store: SessionStore) -> TerminalSession? {
        guard request.statePath == Persistence.stateURL.path, isDirectory(request.directory) else { return nil }
        FolderTrust.accept(request.directory, roots: store.settings.projectRoots)
        var spec = store.newClaudeSpec(in: request.directory)
        spec.claude?.remoteControl = true
        spec.claude?.initialPrompt = request.prompt
        return store.newSession(spec, customName: request.name, select: store.groups.isEmpty)
    }

    // MARK: - Launcher

    static func isLauncher(_ spec: LaunchSpec) -> Bool {
        spec.kind == .claude && (spec.claude?.extraArgs.contains { $0.hasPrefix(launcherMarker) } ?? false)
    }

    /// The session to talk to from the phone: it stays in the Claude app's list and opens the others. Selects
    /// the one already open instead of starting a second.
    @MainActor @discardableResult
    static func openLauncher(in store: SessionStore) -> TerminalSession {
        if let existing = store.allSessions.first(where: { isLauncher($0.spec) }) {
            store.select(existing)
            return existing
        }
        let preferred = (store.settings.defaultDirectory.expandingTilde as NSString).standardizingPath
        let directory = isDirectory(preferred) ? preferred : NSHomeDirectory()
        var spec = store.newClaudeSpec(in: directory)
        spec.claude?.remoteControl = true
        spec.claude?.extraArgs = ["--append-system-prompt", launcherPrompt(projectFolders: store.settings.projectRoots)]
        return store.newSession(spec, customName: launcherName)
    }

    static func launcherPrompt(projectFolders: [String]) -> String {
        var lines = [
            "\(launcherMarker), running in the Conch terminal app on the user's Mac. The user reaches you from the "
                + "Claude app on their phone to start other Claude Code sessions on this Mac.",
            "To start one, run: \"$\(cliVariable)\" new <folder> [--name <name>] [--prompt <first message>]",
            "The new session opens as its own pane in Conch and shows up in the Claude app's Code list within a few "
                + "seconds, under its name (the folder name when no name is given). Tell the user that name.",
            "Pass --prompt when the user says what the session should do, in their words, so it starts working "
                + "straight away. Do not do that work in this session.",
            "Find the folder a project name refers to before running the command, and ask when two could match.",
        ]
        if !projectFolders.isEmpty {
            lines.append("Projects live in: " + projectFolders.joined(separator: ", ") + ".")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Helpers

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static func encode(_ request: OpenRequest) -> String? {
        (try? JSONEncoder().encode(request)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func decode(_ json: String) -> OpenRequest? {
        try? JSONDecoder().decode(OpenRequest.self, from: Data(json.utf8))
    }
}

private extension String {
    var trimmedOrNil: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Menu

extension AppDelegate {
    func addPhoneLauncherMenuItem(to menu: NSMenu) {
        let item = NSMenuItem(title: "Open \(RemoteOpen.launcherName)",
                              action: #selector(PhoneLauncherMenuTarget.openLauncher(_:)), keyEquivalent: "")
        item.target = PhoneLauncherMenuTarget.shared
        item.toolTip = "A Claude session you reach from the Claude app to start other sessions on this Mac"
        menu.addItem(item)
    }
}

extension AppActions {
    static func openPhoneLauncher() {
        showMainWindow()
        RemoteOpen.openLauncher(in: SessionStore.shared)
    }
}

/// Menu items keep a weak target, so the shared instance keeps this one alive.
@MainActor
final class PhoneLauncherMenuTarget: NSObject {
    static let shared = PhoneLauncherMenuTarget()

    @objc func openLauncher(_ sender: Any?) {
        AppActions.openPhoneLauncher()
    }
}
