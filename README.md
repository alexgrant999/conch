Conch

A native macOS terminal manager for running coding assistants side by side in your project folders.

![Conch main window with sessions grouped by project in the sidebar](docs/media/hero.png)

Install

    brew install --cask alexgrant999/conch/conch

Or download the zip from the [latest release](https://github.com/alexgrant999/conch/releases/latest), unzip it and drag Conch into Applications.

Requirements

macOS 14 or later on Apple Silicon. Install the coding CLI you want to use on your login shell's PATH.

What you get

Open a folder with Cmd+O and choose Claude Code, Codex, Codex with Ollama, Aider with Ollama, or a custom CLI. Drop a folder on the Dock icon to start your default assistant there.

A status for every session: working, finished, or waiting for you. Cmd+J jumps to the next one that needs you. Notifications and a dock badge too. With Apple Intelligence on, each notification says what the session did, and Shift+Cmd+J catches you up on all of them, written on your Mac. Sessions keep running when you quit Conch and reconnect when you open it again.

![A session finishes, gets a green check in the sidebar, and Cmd+J jumps to it](docs/media/demo.gif)

A sidebar grouped by project, splits, and Quick Open (Cmd+P) for projects, sessions and recent conversations.

Sessions survive quitting. Reopen Conch and every Claude conversation resumes where it was.

Context use per session in the sidebar, and your plan's 5-hour and weekly limits in the toolbar.

Run Codex sessions alongside Claude, and have each review the other's work: Ask Codex to Review opens Codex beside a Claude session, and its findings go back to Claude to fix.

Switch a session's model from the toolbar, either the latest Fable, Opus, Sonnet or Haiku or a specific version such as Opus 4.8. Each session keeps its model when Conch reopens.

Git worktrees: start a Claude session in its own worktree and branch with one shortcut (Cmd+Option+N).

Voice: dictate into any app, or say what you want done and Claude moves the mouse, types and runs your sessions. Speech is transcribed on your Mac, and Conch asks before it sends, buys or deletes. Needs macOS 26.

Checks: Claude prompts that run on a schedule through launchd, even while Conch is closed, such as a morning brief or an hourly inbox watch. Edit the prompt and schedule in the Checks window, read each run's reply, and open any run as a Claude session to follow up.

Native AppKit and SwiftUI with SwiftTerm. No Electron. MIT licensed.

![Quick Open palette listing projects, sessions and recent conversations](docs/media/quick-open.png)

Build from source

You need Swift 5.10 or later (Xcode or the Command Line Tools).

    swift build && "$(swift build --show-bin-path)/Conch"   # quick run, no notifications (no bundle id)
    scripts/build-app.sh                                     # builds build/Conch.app
    scripts/build-app.sh --install                           # builds, copies into /Applications and opens it
    scripts/smoke-test.sh                                    # end-to-end checks against throwaway state

Notifications and the dock badge only work from the .app bundle, because UNUserNotificationCenter needs a bundle identifier.

Learn more

Shortcuts, project layouts, usage limits, the Older section and everything else are in [the full guide](docs/guide.md). SPEC.md is the behaviour spec.

License

MIT, see LICENSE.
