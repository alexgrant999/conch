import Foundation

enum CodingAssistant: String, CaseIterable {
    case claude, codex, codexOllama, aider, custom

    var name: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .codexOllama: return "Codex (Ollama)"
        case .aider: return "Aider (Ollama)"
        case .custom: return "Custom CLI"
        }
    }
}

extension SessionStore {
    /// Capture the launch settings in the pane. Changing the default only affects future sessions.
    func assistantSpec(_ assistant: CodingAssistant, in dir: String?) -> LaunchSpec? {
        let directory = resolvedDirectory(dir)
        let model = settings.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines)
        switch assistant {
        case .claude:
            return newClaudeSpec(in: directory)
        case .codex:
            return .codex(directory)
        case .codexOllama:
            var spec = LaunchSpec.codex(directory)
            spec.codex?.extraArgs = ["--oss", "--local-provider", "ollama"]
            if !model.isEmpty { spec.codex?.extraArgs.append("--model=\(model)") }
            return spec
        case .aider:
            return LaunchSpec(kind: .aider, cwd: directory, aiderModel: model.isEmpty ? "qwen2.5-coder:7b" : model)
        case .custom:
            let command = settings.customAssistantCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { return nil }
            return LaunchSpec(kind: .custom, cwd: directory, command: command)
        }
    }
}
