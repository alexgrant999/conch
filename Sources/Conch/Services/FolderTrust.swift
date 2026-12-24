import Foundation

/// Claude Code asks "do you trust this folder?" the first time it runs somewhere, and the question can only be
/// answered at the Mac. A session asked for from the phone would sit behind it and never reach the Claude app, so
/// `Conch new` records the answer first, for folders inside the user's project folders only.
enum FolderTrust {
    static var configURL: URL {
        if let custom = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom.expandingTilde, isDirectory: true).appendingPathComponent(".claude.json")
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent(".claude.json")
    }

    static func isInside(_ directory: String, roots: [String]) -> Bool {
        let path = URL(fileURLWithPath: directory).resolvingSymlinksInPath().path
        return roots.contains { root in
            let resolved = URL(fileURLWithPath: root.expandingTilde).resolvingSymlinksInPath().path
            return path == resolved || path.hasPrefix(resolved.hasSuffix("/") ? resolved : resolved + "/")
        }
    }

    /// Marks `directory` as trusted in Claude Code's config. Returns whether the folder is trusted afterwards.
    /// Leaves the file alone when the folder is outside `roots`, already trusted, or the config cannot be read.
    @discardableResult
    static func accept(_ directory: String, roots: [String]) -> Bool {
        guard isInside(directory, roots: roots) else { return false }
        let url = configURL
        let lock = url.path + ".lock"
        // Claude Code guards its own writes with this lock folder. Wait briefly for it, then go ahead regardless.
        var locked = false
        for _ in 0..<20 {
            if mkdir(lock, 0o755) == 0 { locked = true; break }
            usleep(50_000)
        }
        defer { if locked { rmdir(lock) } }

        guard let data = try? Data(contentsOf: url),
              var config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        var projects = config["projects"] as? [String: Any] ?? [:]
        var project = projects[directory] as? [String: Any] ?? [:]
        if project["hasTrustDialogAccepted"] as? Bool == true { return true }
        project["hasTrustDialogAccepted"] = true
        projects[directory] = project
        config["projects"] = projects

        guard let output = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .withoutEscapingSlashes]) else {
            return false
        }
        let temporary = url.path + ".conch.\(getpid())"
        guard FileManager.default.createFile(atPath: temporary, contents: output, attributes: [.posixPermissions: 0o600]) else {
            return false
        }
        guard rename(temporary, url.path) == 0 else {
            unlink(temporary)
            return false
        }
        return true
    }
}
