import Foundation

/// Decides, in code, which of Claude's actions wait for a yes. The prompt asks Claude to be careful too, but text on
/// screen can talk a model into things, so the actions that cannot be taken back are checked here. Pure.
enum VoiceRisk {
    enum Verdict: Equatable {
        case allow
        /// Shown to the user as a question.
        case ask(String)
        /// Told to Claude.
        case refuse(String)
    }

    struct Target: Equatable {
        var app: String
        var bundleID: String
        /// Label of the element under the pointer, or holding the keyboard. "" when there is none.
        var label: String = ""
        var isPassword = false
        /// Settings of Conch itself.
        var isConchSettings = false
    }

    private static let riskyWords: Set<String> = [
        "send", "submit", "post", "publish", "tweet", "share", "reply", "buy", "pay", "purchase", "order", "checkout",
        "subscribe", "unsubscribe", "donate", "transfer", "withdraw", "delete", "remove", "erase", "trash", "discard",
        "wipe", "empty", "reset", "revoke", "confirm", "approve", "authorize", "allow", "accept", "agree", "sign",
        "merge", "deploy", "install", "uninstall", "overwrite", "replace", "quit", "restart", "shutdown", "book",
    ]
    private static let terminals: Set<String> = [
        ConchInfo.bundleID, "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "com.github.wez.wezterm",
    ]
    private static let senders: Set<String> = [
        "com.apple.MobileSMS", "com.apple.mail", "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp",
        "com.hnc.Discord", "ru.keepcoder.Telegram", "org.whispersystems.signal-desktop", "com.microsoft.teams2",
        "com.facebook.archon", "com.microsoft.Outlook",
    ]
    private static let systemSettings = "com.apple.systempreferences"
    /// Permission and password windows. Nobody but the user answers those.
    private static let guarded: Set<String> = [
        "com.apple.SecurityAgent", "com.apple.UserNotificationCenter", "com.apple.LocalAuthentication.UIAgent",
        "com.apple.coreservices.uiagent",
    ]

    static func click(on target: Target) -> Verdict {
        if guarded.contains(target.bundleID) { return .refuse("Only the user can answer this system window.") }
        if target.bundleID == systemSettings { return .ask("Click \(quoted(target.label)) in System Settings?") }
        if target.isConchSettings { return .ask("Change \(quoted(target.label)) in Conch's settings?") }
        let words = VoiceGrammar.normalize(target.label).split(separator: " ").map(String.init)
        // A long label is a message or an article that happens to contain the word, not a button.
        if words.count <= 8, !riskyWords.isDisjoint(with: words) || VoiceGrammar.normalize(target.label).contains("log out") {
            return .ask("Click \(quoted(target.label)) in \(target.app)?")
        }
        return .allow
    }

    static func press(_ combo: KeyCombo, in target: Target) -> Verdict {
        if guarded.contains(target.bundleID) { return .refuse("Only the user can answer this system window.") }
        let submits = combo.key == "return"
        if submits, terminals.contains(target.bundleID) { return .ask("Press Return in \(target.app)?") }
        if submits, senders.contains(target.bundleID) { return .ask("Press Return in \(target.app)? It may send the message.") }
        if submits, combo.modifiers.contains(.cmd) { return .ask("Press ⌘Return in \(target.app)? It may send.") }
        if submits || combo.key == "space" {
            // The keyboard can press a focused button just as well as the mouse can.
            if case .ask = click(on: target) { return .ask("Press \(quoted(target.label)) in \(target.app)?") }
        }
        if combo.key == "delete", combo.modifiers.contains(.cmd), target.bundleID == "com.apple.finder" {
            return .ask("Move the selected files to the Trash?")
        }
        if combo.key == "q", combo.modifiers.contains(.cmd) { return .ask("Quit \(target.app)?") }
        if combo.key == "d", combo.modifiers == [.cmd, .shift], target.bundleID == "com.apple.mail" {
            return .ask("Send this email?")
        }
        return .allow
    }

    static func type(_ text: String, in target: Target) -> Verdict {
        if target.isPassword { return .refuse("That is a password field. Ask the user to type it themselves.") }
        if guarded.contains(target.bundleID) { return .refuse("Only the user can answer this system window.") }
        if text.contains(where: \.isNewline), terminals.contains(target.bundleID) || senders.contains(target.bundleID) {
            return .ask("Type and send “\(short(text))” in \(target.app)?")
        }
        return .allow
    }

    /// A message to a Conch session. Fine without asking when the user named the session or project out loud and it
    /// is an assistant. Otherwise something on screen may have put Claude up to it.
    static func send(_ text: String, toSession name: String, project: String, isShell: Bool, heard: String) -> Verdict {
        let spoken = VoiceGrammar.normalize(heard).replacingOccurrences(of: " ", with: "")
        let named = [name, project].contains { candidate in
            let key = VoiceGrammar.normalize(candidate).replacingOccurrences(of: " ", with: "")
            return key.count >= 3 && spoken.contains(key)
        }
        if named, !isShell { return .allow }
        return .ask("\(isShell ? "Run" : "Send") “\(short(text))” in \(name)?")
    }

    /// Lessons outlive the conversation, so one the user did not ask for out loud waits for a yes. A web page could
    /// have put Claude up to it.
    static func remember(_ text: String, heard: String) -> Verdict {
        let spoken = " " + VoiceGrammar.normalize(heard) + " "
        let asked = [" remember ", " forget ", " from now on ", " next time ", " always ", " never "].contains { spoken.contains($0) }
        return asked ? .allow : .ask("Remember “\(text)”?")
    }

    static func forget(_ text: String, heard: String) -> Verdict {
        if case .allow = remember(text, heard: heard) { return .allow }
        return .ask("Forget “\(text)”?")
    }

    static func open(url: String) -> Verdict {
        let scheme = URLComponents(string: url)?.scheme?.lowercased()
        return scheme == "https" || scheme == "http" ? .allow : .refuse("Only http and https links can be opened.")
    }

    private static func quoted(_ label: String) -> String { label.isEmpty ? "this" : "“\(short(label))”" }

    static func short(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 80 ? String(line.prefix(79)) + "…" : line
    }
}
