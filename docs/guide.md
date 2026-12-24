Conch guide

Conch runs coding assistants and terminals side by side on macOS. For install steps and a quick overview, see the [README](../README.md).

Requirements

macOS 14 or later on Apple Silicon. Install each assistant you want to use on your login shell's PATH. When one is missing, its pane says how to install it and opens a plain shell instead. Building from source requires Swift 5.10 or later.

Notifications and the dock badge only work from the .app bundle, because UNUserNotificationCenter needs a bundle identifier. A plain `swift build` run has none.

Open a folder

Click Open Folder in the sidebar or press Cmd+O. Choose a directory and use **Open with** to select the assistant for that session. Dragging folders onto the sidebar or Dock icon, or running `open -a Conch .` in a project, starts the default assistant in each folder.

Choose your default under Settings → Coding assistants. Cmd+N starts it in the active folder and Cmd+Shift+D opens it in a split. Use Session → New Session With or Split Right Using to pick a different assistant for one pane.

Local assistants

For Aider, install `aider` and Ollama, start Ollama, and download the default model with `ollama pull qwen2.5-coder:7b`. Then select **Aider (Ollama)** in the folder picker. Set the Ollama model field to use another installed model tag. Conch gives each Aider pane its own chat history file and restores it when the pane reopens. [Aider's Ollama setup](https://aider.chat/docs/llms/ollama.html)

**Codex (Ollama)** uses the installed Codex CLI and its local provider. An empty Ollama model field uses the Codex CLI's default for that provider. Choose a tool-capable model for Codex. [Codex with Ollama](https://docs.ollama.com/integrations/codex)

**Custom CLI** runs the command you enter in Settings, such as `opencode`. Conch saves the folder and command with the pane and runs it again on restore. Use that CLI's own session picker to return to a conversation.

How sessions work

Every session is a pty running your login shell. A Claude session runs `claude --session-id <uuid>` inside it and drops you into a shell when Claude exits. On relaunch it comes back as `claude --resume <uuid>`, so sessions survive quitting the app.

Sessions also keep running while Conch is closed (Settings, Keep sessions running when Conch quits, on by default). Each program runs inside a small helper, ConchHolder, that stays alive when Conch quits. The next launch reconnects every pane to its program and replays the last screenful or so of output, so a long Claude task, a build or a dev server carries on through a restart or an update of Conch. Closing a pane still ends its program, and Quit and End Sessions (Option+Cmd+Q) ends them all. Programs do not survive a restart of the Mac. Then sessions come back the old way: Claude and Codex resume their conversation and shells start fresh. With Remote Control on (the default, in Settings), new Claude sessions also appear in claude.ai/code and the Claude mobile app.

Copy in a Claude session gives you the text the way Claude wrote it: the response marker and the two-space indent are dropped and lines Claude Code wrapped at the edge of the pane are joined back into paragraphs, so a message or a command pastes cleanly. Lists, tables and short lines stay as they are, and shell sessions copy exactly what is on screen. Turn it off in Settings, Claude, Clean up copied text.

A web session (Cmd+Shift+N) runs `claude --cloud` with a task description, or attaches to an existing one when you paste a `session_...` id or claude.ai/code link into Quick Open.

To bring a Claude Code session from another terminal into Conch, exit it there, then paste its session id (or the `claude --resume <id>` line) into Quick Open and pick Resume Claude session. It reopens in the folder it ran in and from then on restores with the app like any other session.

Open sessions from your phone

A session with Remote Control on shows in the Claude app, but the app has no button for starting one on your Mac. The Phone Launcher fills that gap. Choose Session, Open Phone Launcher (also in the command palette) once, before you leave. It is a Claude session named Phone Launcher that stays in the app's Code list. Open it on your phone and say what you want, such as "open a session in acme-web and fix the booking form". It runs `Conch new` on your Mac, and the new session opens as its own pane and appears in the Code list a few seconds later. Your Mac has to stay awake, which Conch looks after: while an assistant session is working, and for an hour after the last one stops, it holds off idle sleep (Settings, Keep the Mac awake while sessions work, on by default). The display can still sleep. Closing the lid or choosing Sleep still sleeps the Mac, and so does quitting Conch followed by the usual idle time.

`Conch new <folder> [--name <name>] [--prompt <first message>]` is what it runs, and any session or script can use it. Panes have the path to it in `$CONCH_CLI`. The new session always has Remote Control on, and it does not take the selection from the pane you are using. If Conch is closed, the command starts it.

Claude Code asks whether you trust a folder the first time it runs there, and that question can only be answered at the Mac. So that it cannot hold a session back, `Conch new` marks the folder as trusted before it starts, for folders inside your project folders (Settings, Projects). Anywhere else the question still appears, and the session reaches the Claude app once you answer it.

Quick Open

Quick Open (Cmd+P) lists sessions, layouts, folders and projects. It also lists your recent Claude conversations from ~/.claude/projects, titled by their /rename name or Claude Code's own title. Pick one to resume it in its folder. Headless `claude -p` runs and conversations whose folder no longer exists are left out. Type a project's name and its folder comes first, so Return starts your default assistant there. A session or conversation whose own title matches what you typed better stays above it.

![Quick Open palette listing projects, sessions and recent conversations](media/quick-open.png)

Status in the sidebar

A spinner while a session is printing, a green check when it finished while you were looking elsewhere, an orange dot when it rang the bell or sent a desktop notification (Claude waiting for input or permission), and a small dot for unread output. Finished and waiting sessions also post a macOS notification and count toward the dock badge and the menu bar item (Settings, Show in menu bar). Cmd+J jumps to the next one: waiting before finished, oldest first.

Sorting the sidebar

The arrows button at the top of the sidebar (or View, Sort Sessions By, or the palette) sets the order of the session list. A project's sessions always stay together under its header, so a project moves as a block, to where its first session sorts.

- Needs Attention (the default): sessions waiting for your input come first, then ones that finished while you were elsewhere, each oldest first, the same order Cmd+J jumps in. Next come assistants sitting idle at their prompt, and last the ones still working, plain terminals and exited sessions. The session you are in never drops while you are in it, so clicking a finished one or sending it a message does not move it. It takes its new place once you select another. A session moves within a couple of seconds of finishing or starting work.
- Recently Active: most recently typed into, printing or on screen first. Sessions used in the last minute are not reordered among themselves, so busy ones do not keep trading places.
- Name: projects by name, sessions by name within each.
- Order Opened: nothing moves by itself.

Cmd+1 to 9 and Next and Previous Session follow the order on screen.

Catch up

With Apple Intelligence on (macOS 26 or later), Conch reads the end of a session's screen when it finishes or starts waiting and writes one line about it, such as "Build failed due to a type error in EventTable.tsx" or "Wants to run npx prisma migrate deploy". That line becomes the notification text and the session's subtitle in the menu bar item. Shift+Cmd+J (or Catch Up in the palette or the menu bar item) opens a list of everything that needs you and everything still running out of sight, one line each. Click a row to go to that session. It all runs on the Mac with Apple's on-device model, so nothing is sent anywhere and it costs nothing. Without Apple Intelligence the list still works with the plain Finished and Waiting wording.

Older

Sessions you have not used for 6 hours move to the Older section at the bottom of the session list, so the ones you are working in stay at the top. Used means typed into, printing output, or on screen, and the selected session never moves. A split moves as a whole once every pane in it has been idle that long. A session comes back when you type into it, it prints, or you select it, and returns to its project at the place it had. Older is sorted the same way as the rest of the list. Rows in Older start their second line with the project's name. The header's arrow folds the section away, and it then shows how many sessions it holds. Settings, Move idle sessions to Older after, sets the time (1 to 24 hours) or turns it off. Last active times are saved with the sessions, so this survives a relaunch.

Project layouts

Save Layout for This Project (Session menu or palette) saves the selected group's panes, for example Claude on the left and `npm run dev` on the right. Quick Open lists it as "`<project>` layout": Return opens it as one new group (each Claude pane starts a new conversation), Cmd+Return deletes it. Set Startup Command on a terminal pane runs that command when the pane starts and again every time Conch reopens. Layouts live in layouts.json next to state.json.

Worktrees

New Claude in Worktree (Cmd+Option+N) runs `claude --worktree=<name>` from the repo root, so the session works in its own git worktree and branch under `<repo>/.claude/worktrees/`. A branch icon marks it in the sidebar. Claude Code only starts in a worktree once the repo folder itself is trusted, so run `claude` there once first if it says workspace trust is not accepted.

Context

Claude sessions start with `--settings` pointing at a small statusline wrapper next to state.json. It saves the statusline data Claude Code produces (context used, window size, current conversation) for Conch, then runs your own statusline, so that keeps working. Your settings files are not changed. The sidebar shows each Claude session's context use (grey under 60%, orange from 60%, red from 80%) with advice in the tooltip. Compact, Compact With Focus, Clear Conversation and Hand Off to New Session (Session menu and palette) work on an idle Claude session. Hand Off asks Claude to write `.claude/handoff.md`, then opens a new Claude session that reads it. After a /clear, Conch follows the new conversation, so a relaunch resumes the right one.

Model

The toolbar shows the model the selected Claude session is running, for example Opus 5.5. Click it for a submenu per family (Fable, Opus, Sonnet, Haiku). Each one starts with Latest, which follows the newest model of that family, then lists the specific versions, for example Opus 5.5, Opus 5 and Opus 4.8 down to Opus 4.5. The checkmark shows which one the session is on. Other Model… takes any model id Claude Code accepts, for models the menu does not list. The Session menu has the same choices under Model. In Quick Open, Switch Model to Latest Opus and the other families are always listed, and typing finds the specific versions, for example "model 4.8". Conch types `/model <name>` at Claude's prompt, so it only switches while Claude is waiting at an empty prompt, the same as Compact. Claude Code also saves that model as its own default for new sessions.

Each session keeps its model when Conch reopens, including one you changed by typing /model yourself, because Conch passes `--model` when it resumes the conversation. A session on Latest stays on Latest, so it moves up when a newer model of that family comes out. Settings, Claude, Model for new Claude sessions picks the model new sessions start with, a Latest family or a specific version. Claude Code's default, the first choice, leaves it to Claude Code.

Codex and reviews

Session → New Session With → Codex (or New Codex Session in the command palette) runs OpenAI's Codex CLI in the active folder. It needs `codex` on your login shell's PATH and works like a Claude session in the sidebar: working, finished and waiting, ⌘J, notifications. Codex picks its own session ids, so Conch reads the id from the session file Codex writes in ~/.codex/sessions and passes `codex resume <id>` when Conch reopens.

Claude and Codex can check each other's work. On a Claude session that is waiting at its prompt, Session, Ask Codex to Review (also in Quick Open and when you right-click the session in the sidebar) opens Codex beside it and asks it to review the uncommitted changes, or the last commit when nothing is uncommitted, without changing any project files. Codex writes its findings to `.conch/reviews/` in the project. When it has finished, Conch types a message into Claude telling it to read the review, fix what it agrees with and say what it disagrees with. On a Codex session the same item is Ask Claude to Review and works the other way round. Conch waits to hand the review over until Claude is back at an empty prompt, or until Codex is idle with nothing typed into it since the review started, and tells you when the review is ready. The `.conch` folder is added to the repository's `.git/info/exclude`, so reviews are never committed.

Usage

The toolbar shows how much of your Claude plan is used: the 5-hour and weekly limits as small bars (grey under 60%, orange from 60%, red from 80%, reset times in the tooltips), then what the active session's last prompt cost. Claude Code reports these to the statusline wrapper, so nothing extra is fetched, and each part shows once a session has reported it. Click the strip for cost by main model today and this week, and the last prompt's tokens. Costs are Claude Code's own figures at API prices and only cover sessions running in Conch. Claude Code reports one total per session and only its main model, so subagent and background spend counts under the session's main model. Per-model plan limits (an Opus-only weekly cap, for example) are not reported to Conch, so it cannot show them. Limits and daily cost by main model are kept in usage.json next to state.json, for 35 days. Settings, Show usage in toolbar, turns it off.

Project icons

Each row starts with a small icon for its project when there is one. Right-click a row or a section header and pick Set Project Icon: Choose Image (PNG, JPEG, HEIC, ICO or ICNS, Conch keeps a 64 px copy, so the original can move), Use Emoji, or Remove Icon. Without one of your own, Conch uses the project's own icon if it finds one: app/icon.png, src/app/icon.png, app/apple-icon.png, public/apple-touch-icon.png, public/icon.png, public/logo.png, public/favicon.png, app/favicon.ico, src/app/favicon.ico or public/favicon.ico, in the project folder or one level down in site/, web/ or app/. Projects in Desktop, Documents, Downloads and the other privacy-protected folders are never searched. Custom icons are kept in project-icons.json and project-icons/ next to state.json.

Shortcuts

Cmd+/ shows every shortcut inside the app. The main ones:

    Cmd+N               New default assistant session in the active folder
    Cmd+T               New terminal
    Cmd+Shift+N         New web session
    Cmd+Option+N        New Claude session in a git worktree
    Cmd+O               Open folder
    Cmd+Shift+O         Open the current session's project folder in Finder
    Cmd+Shift+C         Copy the current Claude or Codex conversation ID
    Cmd+P               Quick Open (sessions, layouts, recent conversations, folders, projects)
    Cmd+J               Jump to the next session waiting for you
    Cmd+Shift+M         Modules window
    Cmd+Shift+K         Checks window
    Cmd+Shift+P         Command palette
    Cmd+D               Split right with a terminal
    Cmd+Shift+D         Split right with the default assistant
    Cmd+Shift+R         Rename
    Cmd+W               Close
    Cmd+K               Clear scrollback
    Cmd+B               Toggle sidebar
    Cmd+/               Show every keyboard shortcut
    Cmd+1 to Cmd+9      Jump to a session
    Ctrl+Tab            Next session (Ctrl+Shift+Tab previous)
    Cmd+Option+Arrows   Move between panes
    Shift+Return        Newline in Claude Code

State

Sessions and layout are saved to ~/Library/Application Support/Conch/state.json, project layouts to layouts.json, project icons to project-icons.json and project-icons/, and the context statusline wrapper and its readings sit in the same folder. Settings live in UserDefaults under com.alexgrant.conch.

Layout of the code

    Sources/Conch/Contract/   Shared value types
    Sources/Conch/Terminal/   Sessions, pty, activity and attention, launch commands, theme
    Sources/Conch/Model/      Session store, settings, persistence
    Sources/Conch/Services/   Notifications, project scanner
    Sources/Conch/App/        App delegate, window, menus, settings, smoke test
    Sources/Conch/UI/         Sidebar, empty state, command palette

SPEC.md is the behaviour spec.

Modules

This section is only for people who keep a folder of reusable feature modules, each with a module.json. If you do not, skip it. The Modules section stays hidden while the folder has no modules in it. The folder is ~/development/modules unless you change it in Settings, Modules folder.

The Modules section at the bottom of the sidebar lists the modules in that folder with each one's version, number of features and number of projects that installed it. Click a module, press Cmd+Shift+M, or pick "`<name>` module" in the command palette to open the Modules window: features, the projects it was built from, where it is installed (with a "behind" badge when a project has an older version), seams, env vars and dependencies. Open in Claude starts a Claude session in the module's folder. Install in Project lists the projects with a package.json and runs `node <modules folder>/bin/install.mjs <module> <project>` in a new terminal in that project after you confirm, and each project that has the module offers Show Changes (the same command with `--diff`) and Update. Update's confirmation says what install.mjs will do with files the project changed: merge them when its modules.json recorded a commit, overwrite them when it recorded "uncommitted", or write a `<file>.module` copy beside each when it recorded none. These terminals run their command once, so a relaunch brings them back as plain shells.

Voice

Conch can type what you say, and it can run your Mac from what you say. Both work in any app, need macOS 26 or later, and have a menu item under Session and an entry in the palette.

Dictate (Ctrl+Option+D) types your words at the cursor while you are still talking, and tidies up the last few when you pause. Say "stop", "stop typing", "stop reading" or similar to finish.

Voice control (Ctrl+Option+V) does what you ask. Simple commands happen at once, without Claude:

- "open Safari", "switch to acme-web" (an app, or a Conch session or project)
- "click Sign in", "click", "double click", "right click", "move the mouse left"
- "scroll down a little", "scroll to the bottom", "press command shift T", "undo", "new tab"
- "type hello there" types exactly that. "Write a reply to John" is a job for Claude.
- "next session", "next waiting", "start typing" (dictation, then "stop typing" comes back)

Anything else goes to Claude, which sees the front window, moves the mouse, types, uses menus and can read, message and start Conch sessions: "find flights to Bali in March", "tell the acme-web session to run the tests", "what is the api-server session stuck on". Keep talking while it works to correct it or add something.

Tap a shortcut to start and stop, or hold it while you speak. A pill at the top of the screen shows your words while you talk, then what Conch took you to mean ("Run the acme-web tests") and the step it is on. If it heard you wrong, press the stop button in the pill.

Ask to see something and it goes on screen in a card under the pill: "show me my sessions that are waiting", "compare these two plans in a table". The card stays until you close it, also with voice off. Drag it anywhere, and drag an edge to change its width. Say "bigger text" or "smaller text" while a card is showing, or use the two A buttons on it. Say "close the card" or press Esc to put it away. Settings, Voice has the text size and light or dark for both the pill and the card.

To stop, say "stop", press Esc, or just move the mouse while Claude is using it. "Stop reading", "stop scrolling" and so on work too. Esc twice turns voice off, and so do the shortcut, "stop listening" and three minutes of silence.

If something is being read aloud, by the Mac itself (Speak Selection) or by a session using the `say` command, Esc ends that too, as long as voice is on. So does "stop" or "stop reading". With voice off, Option+Esc is the usual macOS shortcut for its own reader.

Conch asks first, by voice or with a button, before a click on something like Send, Buy or Delete, before Return in a terminal or a messaging app, and before anything in System Settings. The check looks at the button itself and does not rely on Claude remembering. It cannot catch everything: a button with no label looks like any other, so watch it around things that matter. Claude never types into password fields or answers macOS permission windows. Commands you say yourself, such as "click Send" or "press return", go ahead without a question. Settings, Voice turns the questions off and picks the model.

Conch hears you and not what your Mac is playing: videos, music, calls and anything read aloud are filtered out of the microphone, and other sound may get a little quieter while voice is on. To have it listen to something on screen, turn that off with the speaker button on the voice pill, or "Ignore sound playing on this Mac" in Settings, the Session menu or the palette. It then hears your speakers through the microphone, so it needs them on, not headphones. Use Dictate for that. In voice control, what is playing could be taken as a request from you. While something is being read aloud with the filter off, voice control only listens for a stop.

Voice control remembers lessons between conversations. Say "remember that the shop means Photoshop" or "from now on open links in Safari", and "forget that" to drop one. If Claude wants to keep something you did not ask for, it asks first. The lessons are plain lines in ~/Library/Application Support/Conch/Voice/lessons.txt, which you can edit, and they go to Claude with your requests.

Speech is turned into text on your Mac and the audio goes nowhere. In voice control, each request to Claude includes your words, the text of the front window, the names of your Conch sessions and, when Claude asks for one, a picture of the screen. It runs on your Claude Code login and counts toward your plan. The simple commands above and dictation send nothing.

Voice control needs Accessibility and Input Monitoring for Conch in System Settings, Privacy & Security, and Screen Recording for pictures. Some versions of macOS call Accessibility Device Control and Data Access. Dictating into Conch's own sessions needs only the microphone.

Checks

A check is a Claude prompt that runs on a schedule, even while Conch is closed: a morning brief, an inbox watch, a weekly report. Open the Checks window with Cmd+Shift+K, the Window menu or "Checks" in the command palette, then New Check. Inbox Watch and Morning Brief start you off with a working prompt. Blank Check starts empty. New checks start turned off, so read the prompt first, then flip the switch.

Each check is a folder in the checks folder (Settings, Checks folder, default ~/Library/Application Support/Conch/Checks) holding check.json (name, schedule and options), prompt.md, and optionally before.sh and after.sh. Conch gives every check its own launchd job in ~/Library/LaunchAgents, so macOS runs it on time whether Conch is open or not, and catches up once after the Mac wakes. A schedule can be every few minutes, every hour, every day, weekdays or once a week. Checks that fire often can be limited to certain hours and to once a day: after a run succeeds the rest of the day's firings do nothing, so an hourly check that only needs to run once still retries every hour when the Mac was asleep or a run failed. A check can skip while the battery is low, keeps the Mac awake while it runs, and is stopped when it runs past its limit.

Runs use `claude -p` in the check's working folder with the model you pick, and with Full access on (the default) they run without permission prompts, since nobody is there to answer them. {{TODAY}}, {{NOW}}, {{LAST_RUN}} (when the last successful run started) and {{CHECK_DIR}} are filled into the prompt. before.sh runs first (a failure stops the run), after.sh runs after Claude ends, even when it fails or the run was cut short, and both get the same values as $TODAY, $NOW, $LAST_RUN and $CHECK_DIR.

The window lists each check's runs with what Claude replied. Every run has its own Claude session, so Open in Conch resumes it and you can ask follow-up questions or have Claude act on what it found. Show Log has the whole run, before.sh and after.sh included. Run Now runs a check in the background straight away, and Test in Terminal runs it in a new terminal with Claude interactive, so you can watch it and step in. Edit with Claude opens Claude in the check's folder: describe the change ("also look at Stripe disputes", "make it hourly on weekdays") and it edits the files. Conch picks the changes up by itself.

Notify me decides when a finished run posts a notification: never, when it fails, or when it has something to say. A reply of just NOTHING counts as nothing to say, so an hourly check can stay silent until something matters. Clicking the notification opens the run. Notifications come from Conch, so they only appear while it is running. The Checks section in the sidebar shows each check's next run or its last failure.

