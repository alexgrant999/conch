import Foundation

extension SmokeTest {
    /// Smoke check 26. Never runs claude: the command line is parsed and launch arguments are built, not run.
    func checkRemoteOpen(directory: String) async {
        var failures: [String] = []
        let state = Persistence.stateURL.path

        if RemoteOpen.parse(["--smoke-test", "x"], workingDirectory: directory) != nil { failures.append("other arguments parsed as a new command") }
        let full = RemoteOpen.parse(["new", ".", "--name", " Fix login ", "--prompt", "-fix the login bug"], workingDirectory: directory)
        let expected = OpenRequest(directory: (directory as NSString).standardizingPath, name: "Fix login",
                                   prompt: "-fix the login bug", statePath: state)
        if full != .success(expected) { failures.append("full command parsed as \(String(describing: full))") }
        for bad in [["new"], ["new", directory, "--name"], ["new", directory, "extra"], ["new", directory + "/missing"], ["new", "--help"]] {
            if case .failure = RemoteOpen.parse(bad, workingDirectory: directory) { continue }
            failures.append("\(bad) was accepted")
        }
        if RemoteOpen.encode(expected).flatMap(RemoteOpen.decode) != expected { failures.append("request did not survive encoding") }

        // A request from a Conch on other state, or for a folder that is gone, opens nothing.
        let before = store.allSessions.count
        var foreign = expected
        foreign.statePath = state + ".other"
        var missing = expected
        missing.directory = directory + "/missing"
        if RemoteOpen.open(foreign, in: store) != nil || RemoteOpen.open(missing, in: store) != nil
            || store.allSessions.count != before {
            failures.append("a foreign or stale request opened a session")
        }

        // The launcher keeps its instructions on a resume, and panes can find the command.
        var spec = LaunchSpec.claude(directory, remoteControl: true)
        spec.claude?.extraArgs = ["--append-system-prompt", RemoteOpen.launcherPrompt(projectFolders: ["~/development"])]
        let argv = LaunchCommand.agentArgv(for: spec, sessionID: UUID(), displayName: RemoteOpen.launcherName, restoring: true) ?? []
        if !RemoteOpen.isLauncher(spec) || RemoteOpen.isLauncher(.claude(directory, remoteControl: true)) {
            failures.append("launcher not told apart from a plain session")
        }
        if !argv.contains("--remote-control=\(RemoteOpen.launcherName)") || !argv.contains(where: { $0.contains("\"$CONCH_CLI\" new") }) {
            failures.append("launcher argv lacks remote control or the command: \(argv.prefix(4))")
        }
        let environment = LaunchCommand.environment(sessionID: UUID(), directory: directory)
        if !environment.contains(where: { $0.hasPrefix("CONCH_CLI=/") }) { failures.append("panes lack CONCH_CLI") }

        failures += checkFolderTrust(directory: directory)

        record("26 open from phone", failures.isEmpty,
               failures.isEmpty ? "command parsing, request checks, folder trust, launcher arguments and CONCH_CLI all hold"
                   : failures.joined(separator: "; "))
    }

    /// Runs against a config of its own, never the user's.
    private func checkFolderTrust(directory: String) -> [String] {
        var failures: [String] = []
        let config = directory + "/trust-config"
        let file = config + "/.claude.json"
        let previous = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
        setenv("CLAUDE_CONFIG_DIR", config, 1)
        defer {
            if let previous { setenv("CLAUDE_CONFIG_DIR", previous, 1) } else { unsetenv("CLAUDE_CONFIG_DIR") }
        }
        let inside = directory + "/projects/app"
        let outside = directory + "/elsewhere"
        let roots = [directory + "/projects"]
        try? FileManager.default.createDirectory(atPath: config, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: inside, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)

        if FolderTrust.accept(inside, roots: roots) { failures.append("trust recorded without a config file") }
        let original = #"{"numStartups":7,"projects":{"/kept":{"lastCost":0.25}}}"#
        FileManager.default.createFile(atPath: file, contents: Data(original.utf8), attributes: [.posixPermissions: 0o600])

        if FolderTrust.accept(outside, roots: roots) || FolderTrust.accept(directory + "/projects-other", roots: roots)
            || (try? String(contentsOfFile: file, encoding: .utf8)) != original {
            failures.append("a folder outside the project folders was trusted")
        }
        let accepted = FolderTrust.accept(inside, roots: roots)
        let written = (try? Data(contentsOf: URL(fileURLWithPath: file)))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let projects = written?["projects"] as? [String: [String: Any]]
        if !accepted || projects?[inside]?["hasTrustDialogAccepted"] as? Bool != true { failures.append("trust was not recorded") }
        if written?["numStartups"] as? Int != 7 || projects?["/kept"]?["lastCost"] as? Double != 0.25 {
            failures.append("the rest of Claude's config changed")
        }
        let mode = (try? FileManager.default.attributesOfItem(atPath: file))?[.posixPermissions] as? Int
        if mode != 0o600 { failures.append("config permissions became \(String(mode ?? 0, radix: 8))") }
        if FileManager.default.fileExists(atPath: file + ".lock") { failures.append("the config lock was left behind") }
        return failures
    }
}
