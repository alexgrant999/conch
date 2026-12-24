import AppKit
import FoundationModels
import SwiftTerm

// Owner: catch up (feature/ai-catch-up).

/// One-line summaries of what a session just did, written by Apple's on-device model (macOS 26 or later with Apple
/// Intelligence on). Made when a session finishes or asks for input while you are not looking, and on demand by
/// Catch Up. The notification, the menu bar list and Catch Up show them. Without the model nothing is stored and
/// those fall back to "Finished" or the program's own message.
@MainActor
final class SessionSummaries: ObservableObject {
    static let shared = SessionSummaries()

    enum Moment {
        case finished
        case waiting
        case working
    }

    @Published private(set) var entries: [UUID: String] = [:]
    private var pending: [UUID: Task<String?, Never>] = [:]

    /// Rows of scrollback read above the visible screen. The excerpt keeps the end of it.
    private static let scrollbackRows = 120
    private nonisolated static let excerptLimit = 3_000
    private nonisolated static let summaryLimit = 160

    var isAvailable: Bool {
        guard #available(macOS 26, *) else { return false }
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    func summary(for sessionID: UUID) -> String? { entries[sessionID] }

    func isPending(_ sessionID: UUID) -> Bool { pending[sessionID] != nil }

    /// Summarises the session's screen and returns the summary, waiting at most `timeout` for it. One that arrives
    /// later is still stored for the menu bar and Catch Up. nil when the model is unavailable or the screen is blank.
    @discardableResult
    func summarize(_ session: TerminalSession, _ moment: Moment, timeout: TimeInterval = 6) async -> String? {
        guard isAvailable else { return nil }
        let rows = session.view.terminalContentSnapshot(region: .history(maximumScrollbackRows: Self.scrollbackRows))?
            .rows.map(\.text) ?? []
        let excerpt = Self.excerpt(from: rows)
        guard !excerpt.isEmpty else { return nil }

        let id = session.id
        pending[id]?.cancel()
        let task = Task.detached { await Self.generate(excerpt, moment) }
        pending[id] = task
        Task { [weak self] in
            let text = await task.value
            // A newer request, or the session being seen or closed, replaced or dropped this one.
            guard let self, self.pending[id] == task else { return }
            self.pending[id] = nil
            if let text { self.entries[id] = text }
        }
        return await withTaskGroup(of: String?.self) { group in
            group.addTask { await task.value }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Called when the session is seen or closed.
    func clear(_ sessionID: UUID) {
        pending.removeValue(forKey: sessionID)?.cancel()
        entries.removeValue(forKey: sessionID)
    }

    /// The end of the screen as plain lines, for the model. Drops Claude Code's input box and status line (the rule
    /// line above the box and everything below it), blank lines and rule lines, then keeps the last
    /// `excerptLimit` characters. Static and pure for the smoke test.
    nonisolated static func excerpt(from rows: [String]) -> String {
        let blank = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{0}"))
        var lines = rows.map { $0.replacingOccurrences(of: "\u{0}", with: " ").trimmingCharacters(in: blank) }
        let rules = lines.indices.filter { isRule(lines[$0]) }
        if rules.count >= 2, lines.count - rules[rules.count - 2] <= 15 {
            lines.removeSubrange(rules[rules.count - 2]...)
        }
        lines = lines.filter { !$0.isEmpty && !isRule($0) }
        var kept: [String] = []
        var length = 0
        for line in lines.reversed() {
            length += line.count + 1
            if length > excerptLimit { break }
            kept.append(line)
        }
        return kept.reversed().joined(separator: "\n")
    }

    /// The model's reply as one line: its first non-empty line without list markers or quotes, capped.
    nonisolated static func clean(_ reply: String) -> String? {
        let line = reply.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let trimmed = line
            .trimmingCharacters(in: CharacterSet(charactersIn: "-*•\"'“”‘’ "))
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count > summaryLimit ? String(trimmed.prefix(summaryLimit - 1)) + "…" : trimmed
    }

    // MARK: Private

    private nonisolated static func isRule(_ line: String) -> Bool {
        line.count >= 20 && line.allSatisfy { $0 == "─" || $0 == "━" || $0 == "═" }
    }

    /// Plain text with permissive guardrails: build logs, diffs and chat with swearing in them would otherwise be
    /// refused. Those guardrails only apply to plain text responses, which is why this is not @Generable.
    private nonisolated static func generate(_ excerpt: String, _ moment: Moment) async -> String? {
        guard #available(macOS 26, *) else { return nil }
        let ask: String
        switch moment {
        case .finished:
            ask = "The program just stopped. Say the outcome: what got done, or what failed and why. Never say " +
                "something was fixed or passed unless the text says so. When the last paragraph starts with ⏺ it is " +
                "the assistant's closing message, so summarise that rather than the tool output above it."
        case .waiting:
            ask = "The program is waiting for the user. Say what it wants, naming the command, file or question, " +
                "for example \"Wants to run npm install in the web folder\"."
        case .working:
            ask = "The program is still working. Say what it is doing right now."
        }
        let session = LanguageModelSession(
            model: SystemLanguageModel(guardrails: .permissiveContentTransformations),
            instructions: """
                You read the end of a terminal in a developer's terminal app. It is usually Claude Code, Codex or a \
                shell command. \(ask) Reply with one sentence of at most 14 words. Name concrete things such as \
                files, tests, commands or features. No preamble.
                """)
        do {
            return clean(try await session.respond(to: excerpt).content)
        } catch is CancellationError {
            return nil
        } catch {
            NSLog("Conch: summary failed: %@", String(describing: error))
            return nil
        }
    }
}
