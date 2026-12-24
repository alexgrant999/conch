import Foundation

// Owner: core agent. Pure functions, no UI.

extension LaunchCommand {
    /// `command` behind a lookup of `program` in the session's own login shell, which has the user's PATH, aliases
    /// and functions (`type` finds all three, so a `claude` alias in .zshrc counts as installed). A missing program
    /// prints what to install instead of the shell's bare "command not found", and the pane then drops into the
    /// shell as usual. Two lines joined by || and &&, not if/then/fi, so fish runs it too.
    static func ifInstalled(_ program: String, run command: String, kind: SessionKind) -> String {
        let found = "type \(shellQuote(program)) >/dev/null 2>&1"
        let lines = missingProgramLines(program, kind: kind)
        let format = "\\033[1m%s\\033[0m\\n" + String(repeating: "%s\\n", count: lines.count - 1) + "\\n"
        let message = (["printf", shellQuote(format)] + lines.map(shellQuote)).joined(separator: " ")
        return "\(found) || \(message)\n\(found) && \(command)"
    }

    /// A bold heading that says the pane is now a plain shell, then how to install the program.
    static func missingProgramLines(_ program: String, kind: SessionKind) -> [String] {
        let heading = "Conch could not find the \(program) command, so this pane is a plain shell."
        switch kind {
        case .claude, .cloud:
            return [heading, "To install Claude Code, run: brew install --cask claude-code",
                    "Then start a new Claude session."]
        case .codex:
            return [heading, "To install Codex, run: brew install --cask codex", "Then start a new Codex session."]
        case .aider:
            return [heading, "To install Aider, run: brew install aider", "Then start a new Aider session."]
        case .custom, .shell:
            return [heading, "Install it, or change the Custom CLI command in Settings → Coding assistants."]
        }
    }

    /// The first word of a custom command when it is a plain program name. nil for a variable assignment or
    /// anything quoted, which then runs unchecked.
    static func programName(of command: String) -> String? {
        guard let first = command.split(whereSeparator: \.isWhitespace).first else { return nil }
        let word = String(first)
        return !word.contains("=") && shellQuote(word) == word ? word : nil
    }
}
