import AppKit

/// What Claude can do on this Mac in voice control. The only tools its process has: no shell, no files.
@MainActor
final class VoiceTools {
    /// Puts a question to the user and waits. False when they say no, stop, or do not answer.
    var ask: ((String) async -> Bool)?
    /// One short line on what is happening, for the panel.
    var note: ((String) -> Void)?
    /// What Claude took the request to be, in a few words.
    var named: ((String) -> Void)?
    /// Puts a result on screen, or takes it away with nil.
    var display: ((VoiceResult?) -> Void)?
    /// The voice windows, which Claude must neither see nor click: the Yes button is the user's.
    var ownWindows: () -> [NSWindow] = { [] }
    var asksFirst: () -> Bool = { AppSettings.shared.voiceAsksFirst }
    /// What the user said, for judging whether they asked for a message to be sent.
    var heard = ""

    private let store: SessionStore
    private var snapshot = ScreenSnapshot()
    private var picture: ScreenReader.Picture?
    /// Set by stop. Nothing runs until the user says something new.
    private(set) var isHalted = false
    private var run = 0
    /// Whether anything on the Mac was touched for the current request. Moving the mouse before that is not a takeover.
    private(set) var hasActed = false
    /// Numbers handed out for sessions. Positions would not do, the sidebar reorders itself.
    private var sessionNumbers: [UUID: Int] = [:]

    init(store: SessionStore) { self.store = store }

    func halt() {
        isHalted = true
        run += 1
    }

    func resume() {
        isHalted = false
        hasActed = false
    }

    struct Reply {
        var text: String
        var jpeg: Data?
        var isError = false
    }

    private struct Problem: Error { var message: String }

    // MARK: - Definitions

    private static let taskProperty: [String: Any] = ["type": "string", "description": "What you took the request to be, 2 to 5 words"]

    static let definitions: [[String: Any]] = [
        [
            "name": "act",
            "description": """
                Do things on the Mac, in order, then get back the front window as it is afterwards. Put every step you \
                are sure of in one call. Stops at the first step that fails.
                Steps by "do":
                open_app {value: app name} | open_url {value: https url}
                click, double_click, right_click {element: id} or {x, y: pixels in the last picture}
                type {value: text} types at the keyboard focus. With element, clicks it first.
                key {value: "cmd+shift+t", "return", "escape", "down"}
                scroll {value: up|down|left|right, amount: lines, default 10}, optionally over element or x, y
                menu {path: ["File", "Export…"]} | move {element or x, y}
                drag {x, y, to_x, to_y} | wait {amount: seconds, up to 5}
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "task": taskProperty,
                    "steps": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "do": ["type": "string", "enum": ["open_app", "open_url", "click", "double_click", "right_click",
                                                                  "type", "key", "scroll", "menu", "move", "drag", "wait"]],
                                "value": ["type": "string"],
                                "element": ["type": "integer"],
                                "x": ["type": "number"], "y": ["type": "number"],
                                "to_x": ["type": "number"], "to_y": ["type": "number"],
                                "amount": ["type": "number"],
                                "path": ["type": "array", "items": ["type": "string"]],
                            ],
                            "required": ["do"],
                        ],
                    ],
                ],
                "required": ["steps"],
            ],
        ],
        [
            "name": "look",
            "description": "Read the front window: its controls with ids, and its text. Set picture true to also get a "
                + "screenshot, for things the list does not show.",
            "inputSchema": ["type": "object", "properties": ["task": taskProperty, "picture": ["type": "boolean"]]],
        ],
        [
            "name": "sessions",
            "description": """
                Conch's own terminal and coding assistant sessions. Use this, not clicking, for anything about them.
                "do": list | show {id} | read {id} gives the end of what is on its screen | send {id, text} types a message \
                and presses Return | new {folder, text: optional first message} starts a Claude session.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "do": ["type": "string", "enum": ["list", "show", "read", "send", "new"]],
                    "id": ["type": "integer"], "text": ["type": "string"], "folder": ["type": "string"],
                    "task": taskProperty,
                ],
                "required": ["do"],
            ],
        ],
        [
            "name": "show",
            "description": """
                Put something on screen for the user to read, in a card over their windows. It replaces the card before it. \
                Give title and text. text is simple Markdown: headings, lists, tables, links. Or change the card: \
                text_size bigger or smaller, look light, dark or system, close true. The size and look also apply to the voice pill.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "title": ["type": "string"], "text": ["type": "string"],
                    "text_size": ["type": "string", "enum": ["bigger", "smaller"]],
                    "look": ["type": "string", "enum": VoiceLook.allCases.map(\.rawValue)],
                    "close": ["type": "boolean"], "task": taskProperty,
                ],
            ],
        ],
        [
            "name": "remember",
            "description": "Keep a lesson for later conversations, or drop one. Give lesson, one short sentence, or forget, "
                + "the number of a lesson. Returns the lessons as they are now.",
            "inputSchema": ["type": "object", "properties": ["lesson": ["type": "string"], "forget": ["type": "integer"]]],
        ],
        [
            "name": "confirm",
            "description": "Ask the user a yes or no question and wait for the answer. Use before anything that sends, "
                + "posts, buys, deletes or changes something for other people, unless a tool already asked.",
            "inputSchema": ["type": "object", "properties": ["question": ["type": "string"]], "required": ["question"]],
        ],
    ]

    func call(_ name: String, _ arguments: [String: Any]) async -> Reply {
        guard !isHalted else { return Self.stopped }
        let current = run
        if let task = (arguments["task"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty {
            named?(VoiceRisk.short(task.split(whereSeparator: \.isNewline).joined(separator: " ")))
        }
        do {
            let reply = try await handle(name, arguments, run: current)
            return current == run ? reply : Self.stopped
        } catch let problem as Problem {
            return Reply(text: problem.message, isError: true)
        } catch {
            return Reply(text: error.localizedDescription, isError: true)
        }
    }

    private static let stopped = Reply(text: "The user stopped this. Do nothing more until they speak again.", isError: true)

    private func handle(_ name: String, _ arguments: [String: Any], run current: Int) async throws -> Reply {
        switch name {
        case "act":
            guard let steps = arguments["steps"] as? [[String: Any]], !steps.isEmpty else { throw Problem(message: "No steps given.") }
            var done = 0
            for step in steps {
                do { try await perform(step) } catch let problem as Problem {
                    let now = await freshSnapshot()
                    throw Problem(message: "Step \(done + 1) (\(step["do"] as? String ?? "?")) failed: \(problem.message)\n"
                        + "\(done) of \(steps.count) steps were done.\n\n\(now.description)")
                }
                guard current == run else { return Self.stopped }
                done += 1
            }
            await MacInput.pause(0.3)
            return Reply(text: "Done.\n\n" + (await freshSnapshot()).description)
        case "look":
            note?("Looking")
            let text = (await freshSnapshot()).description
            guard arguments["picture"] as? Bool == true else { return Reply(text: text) }
            picture = await ScreenReader.picture(hiding: ownWindows().map { CGWindowID($0.windowNumber) })
            guard let picture else {
                return Reply(text: text + "\n\nNo picture: Conch needs Screen Recording in System Settings, Privacy & Security.")
            }
            return Reply(text: text + "\n\nPicture is \(Int(picture.size.width)) by \(Int(picture.size.height)) pixels.", jpeg: picture.jpeg)
        case "sessions":
            return try await sessions(arguments)
        case "show":
            return try show(arguments)
        case "remember":
            if let number = arguments["forget"] as? Int {
                let lessons = VoiceLessons.all()
                guard lessons.indices.contains(number - 1) else { throw Problem(message: "There is no lesson \(number).") }
                try await check(VoiceRisk.forget(lessons[number - 1], heard: heard))
                try VoiceLessons.forget(number)
                note?("Forgot that")
            } else {
                let lesson = arguments["lesson"] as? String ?? ""
                try await check(VoiceRisk.remember(lesson, heard: heard))
                try VoiceLessons.add(lesson)
                note?("Remembering: \(VoiceRisk.short(lesson))")
            }
            let list = VoiceLessons.numbered()
            return Reply(text: list.isEmpty ? "No lessons now." : "Lessons now:\n\(list)")
        case "confirm":
            guard let question = arguments["question"] as? String, !question.isEmpty else { throw Problem(message: "No question given.") }
            return Reply(text: await ask?(question) == true ? "Yes." : "No. Do not do it.")
        default:
            throw Problem(message: "No tool called \(name).")
        }
    }

    private func show(_ arguments: [String: Any]) throws -> Reply {
        var done: [String] = []
        if arguments["close"] as? Bool == true {
            display?(nil)
            done.append("Closed the card.")
        }
        if let size = arguments["text_size"] as? String {
            AppSettings.shared.stepVoiceText(size == "bigger" ? 1 : -1)
            done.append("Text is now \(Int((AppSettings.shared.voiceTextScale * 100).rounded())) percent.")
        }
        if let look = (arguments["look"] as? String).flatMap(VoiceLook.init(rawValue:)) {
            AppSettings.shared.voiceLook = look
            done.append("Look is now \(look.rawValue).")
        }
        let text = (arguments["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            let title = (arguments["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            note?("Showing it on screen")
            display?(VoiceResult(title: title.isEmpty ? "Result" : title, text: String(text.prefix(VoiceResult.longest))))
            // Reaching for the card is not taking the mouse back.
            hasActed = false
            done.append(text.count > VoiceResult.longest ? "On screen, cut off at \(VoiceResult.longest) characters." : "On screen.")
        }
        guard !done.isEmpty else { throw Problem(message: "Give text to show, or a change to the card.") }
        return Reply(text: done.joined(separator: " "))
    }

    /// The front window now. Element ids refer to the latest one handed out.
    @discardableResult
    func freshSnapshot() async -> ScreenSnapshot {
        snapshot = await ScreenReader.snapshot()
        return snapshot
    }

    // MARK: - Steps

    private func perform(_ step: [String: Any]) async throws {
        let value = step["value"] as? String ?? ""
        hasActed = true
        switch step["do"] as? String ?? "" {
        case "open_app":
            note?("Opening \(value)")
            guard await openApp(value) else { throw Problem(message: "No app called “\(value)”.") }
        case "open_url":
            try await check(VoiceRisk.open(url: value))
            guard let url = URL(string: value) else { throw Problem(message: "That is not a link.") }
            note?("Opening \(url.host ?? value)")
            guard NSWorkspace.shared.open(url) else { throw Problem(message: "The link did not open.") }
            await MacInput.pause(0.8)
        case "click": try await click(step, .single)
        case "double_click": try await click(step, .double)
        case "right_click": try await click(step, .right)
        case "move": await MacInput.move(to: try await point(step))
        case "type":
            if step["element"] != nil || step["x"] != nil {
                try await click(step, .single)
                await MacInput.pause(0.1)
            }
            try await check(VoiceRisk.type(value, in: await ScreenReader.focusedTarget()))
            note?("Typing")
            // In pieces, so a stop lands partway through a long text.
            let current = run
            for piece in Self.pieces(value) {
                guard current == run else { return }
                await MacInput.type(piece)
            }
        case "key":
            guard let combo = KeyCombo(value) else { throw Problem(message: "“\(value)” is not a key.") }
            try await check(VoiceRisk.press(combo, in: await ScreenReader.focusedTarget()))
            note?("Pressing \(value)")
            guard await MacInput.press(combo) else { throw Problem(message: "This keyboard layout has no “\(value)”.") }
            await MacInput.pause(0.1)
        case "scroll":
            guard let direction = ScrollDirection(rawValue: value) else { throw Problem(message: "Scroll up, down, left or right.") }
            if step["element"] != nil || step["x"] != nil {
                await MacInput.move(to: try await point(step))
            } else {
                await pointAtFrontWindow()
            }
            note?("Scrolling \(value)")
            await MacInput.scroll(direction, lines: min(max(Self.number(step["amount"]).map { Int($0) } ?? 10, 1), 200))
        case "menu":
            guard let path = step["path"] as? [String], path.count > 1 else { throw Problem(message: "Give a menu and an item.") }
            note?(path.joined(separator: " → "))
            let front = NSWorkspace.shared.frontmostApplication
            try await check(VoiceRisk.click(on: .init(app: front?.localizedName ?? "", bundleID: front?.bundleIdentifier ?? "",
                                                      label: path.last ?? "")))
            if let problem = await ScreenReader.pickMenu(path) { throw Problem(message: problem) }
            await MacInput.pause(0.2)
        case "drag":
            guard let x = Self.number(step["to_x"]), let y = Self.number(step["to_y"]), let picture else {
                throw Problem(message: "Dragging needs a picture first, then x, y, to_x and to_y.")
            }
            note?("Dragging")
            let start = try await point(step)
            try await check(VoiceRisk.click(on: await ScreenReader.target(at: start)))
            await MacInput.drag(from: start, to: picture.point(x: x, y: y))
        case "wait":
            await MacInput.pause(min(max(Self.number(step["amount"]) ?? 1, 0), 5))
        case let other:
            throw Problem(message: "No step called “\(other)”.")
        }
    }

    private func click(_ step: [String: Any], _ kind: MouseClick) async throws {
        let target = try await point(step)
        var under = await ScreenReader.target(at: target)
        // The list can name what a hit test cannot.
        if under.label.isEmpty, let id = step["element"] as? Int, let item = snapshot.element(id) { under.label = item.label }
        note?(under.label.isEmpty ? "Clicking" : "Clicking \(VoiceRisk.short(under.label))")
        try await check(VoiceRisk.click(on: under))
        await MacInput.move(to: target)
        await MacInput.click(kind)
        await MacInput.pause(0.15)
    }

    /// Asks or refuses as the rules say. Throws unless the step may go ahead.
    private func check(_ verdict: VoiceRisk.Verdict) async throws {
        switch verdict {
        case .allow: return
        case .refuse(let reason): throw Problem(message: reason)
        case .ask(let question):
            guard asksFirst() else { return }
            let front = NSWorkspace.shared.frontmostApplication
            guard await ask?(question) == true else { throw Problem(message: "The user said no.") }
            // Answering must not have moved the keyboard to another app.
            if let front, NSWorkspace.shared.frontmostApplication != front {
                front.activate()
                await MacInput.pause(0.3)
            }
        }
    }

    private func point(_ step: [String: Any]) async throws -> CGPoint {
        var target: CGPoint
        if let id = step["element"] as? Int {
            guard let item = snapshot.element(id) else { throw Problem(message: "No element \(id) in the latest list.") }
            guard let frame = await ScreenReader.currentFrame(of: item) else { throw Problem(message: "Element \(id) is gone.") }
            target = CGPoint(x: frame.midX, y: frame.midY)
        } else if let x = Self.number(step["x"]), let y = Self.number(step["y"]) {
            guard let picture else { throw Problem(message: "x and y need a picture first. Call look with picture true.") }
            target = picture.point(x: x, y: y)
        } else {
            throw Problem(message: "Say which element, or x and y.")
        }
        if ownWindows().contains(where: { $0.isVisible && Self.quartzFrame(of: $0).insetBy(dx: -4, dy: -4).contains(target) }) {
            throw Problem(message: "That spot is under Conch's voice pill or card, which only the user can click. Scroll the window, or close the card with show.")
        }
        guard NSScreen.screens.contains(where: { Self.quartzFrame($0.frame).contains(target) }) else {
            throw Problem(message: "That spot is off screen. Scroll to it first.")
        }
        return target
    }

    /// Scrolling goes to whatever is under the pointer, which may be another app's window.
    func pointAtFrontWindow() async {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let bounds = windows.first(where: { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 })
                .flatMap({ $0[kCGWindowBounds as String] as? NSDictionary }).flatMap({ CGRect(dictionaryRepresentation: $0) }),
              !bounds.contains(MacInput.pointer) else { return }
        await MacInput.move(to: CGPoint(x: bounds.midX, y: bounds.midY))
    }

    static func quartzFrame(of window: NSWindow) -> CGRect { quartzFrame(window.frame) }

    /// AppKit counts up from the bottom of the main display, Quartz down from its top.
    private static func quartzFrame(_ frame: NSRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
    }

    private static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

    private static func pieces(_ text: String) -> [String] {
        var rest = Substring(text)
        var out: [String] = []
        while !rest.isEmpty {
            out.append(String(rest.prefix(24)))
            rest = rest.dropFirst(24)
        }
        return out
    }

    // MARK: - Apps

    /// Opens or brings forward the app of this name. False when there is none.
    func openApp(_ name: String) async -> Bool {
        guard let url = AppFinder.find(name) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        guard let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration) else { return false }
        // Wait for its window, or the next step types into the app before it.
        for _ in 0..<30 where NSWorkspace.shared.frontmostApplication != app { await MacInput.pause(0.1) }
        await MacInput.pause(0.25)
        return true
    }

    static var stayedBehind: String {
        "Conch did not come to the front. \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "Another app") is still there."
    }

    /// Shows Conch's window in front of the other apps. False when macOS kept another app there. `NSApp.activate` alone
    /// is only a request, which macOS turns down when you are busy in another app.
    func bringConchForward() async -> Bool {
        AppActions.showMainWindow()
        // A test run never takes focus.
        guard !ConchInfo.isIsolated else { return true }
        func isInFront() async -> Bool {
            for _ in 0..<15 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() { return true }
                await MacInput.pause(0.1)
            }
            return false
        }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() { return true }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
        return await isInFront()
    }

    // MARK: - Conch sessions

    private func sessions(_ arguments: [String: Any]) async throws -> Reply {
        let all = store.allSessions
        func chosen() throws -> TerminalSession {
            guard let id = arguments["id"] as? Int, let session = all.first(where: { sessionNumbers[$0.id] == id }) else {
                throw Problem(message: "No such session. Call list first.")
            }
            return session
        }
        let text = (arguments["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch arguments["do"] as? String ?? "" {
        case "list":
            return Reply(text: sessionList())
        case "show":
            let session = try chosen()
            note?("Showing \(session.displayName)")
            AttentionJump.show(session, store: store)
            guard await bringConchForward() else { throw Problem(message: "\(session.displayName) is selected, but \(Self.stayedBehind)") }
            return Reply(text: "Showing \(session.displayName).")
        case "read":
            let session = try chosen()
            note?("Reading \(session.displayName)")
            let lines = session.bufferText().split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces.union(.controlCharacters)) }.filter { !$0.isEmpty }
            return Reply(text: "\(session.displayName), \(Self.state(session)). The end of its screen:\n" + String(lines.suffix(70).joined(separator: "\n").suffix(5000)))
        case "send":
            let session = try chosen()
            guard !text.isEmpty else { throw Problem(message: "No text given.") }
            let isShell = session.spec.kind == .shell || session.foregroundProcess == nil
            try await check(VoiceRisk.send(text, toSession: session.displayName, project: project(of: session), isShell: isShell, heard: heard))
            note?("Telling \(session.displayName)")
            // Return would pick the highlighted answer, which can approve a command nobody has read.
            if !isShell, ContextActions.isShowingChoice(session) {
                throw Problem(message: "“\(session.displayName)” is waiting for the user to pick an answer. Show it to them, they have to answer it.")
            }
            if !isShell, ContextActions.promptState(session) == .draft {
                throw Problem(message: "“\(session.displayName)” has unsent text in its prompt. The user has to send or clear it first.")
            }
            // A newline would send the first half on its own.
            ContextActions.type(text.split(whereSeparator: \.isNewline).joined(separator: " "), into: session)
            return Reply(text: "Sent to \(session.displayName).")
        case "new":
            guard let folder = arguments["folder"] as? String, let directory = folderNamed(folder) else {
                throw Problem(message: "No folder like that in the project folders.")
            }
            note?("Starting a session in \(directory.lastPathComponentOrSelf)")
            var spec = store.newClaudeSpec(in: directory)
            spec.claude?.initialPrompt = text.isEmpty ? nil : text
            let session = store.newSession(spec)
            let isInFront = await bringConchForward()
            return Reply(text: "Started a session in \(directory). Its id is \(number(of: session))."
                + (isInFront ? "" : " But \(Self.stayedBehind)"))
        default:
            throw Problem(message: "Say list, show, read, send or new.")
        }
    }

    /// One line per open session, which also goes along with every request.
    func sessionList() -> String {
        guard !store.allSessions.isEmpty else { return "No sessions are open." }
        return store.allSessions.map { session in
            "[\(number(of: session))] \(session.displayName), \(session.spec.kind.rawValue), project \(project(of: session)), "
                + Self.state(session) + (session === store.activeSession ? ", selected" : "")
        }.joined(separator: "\n")
    }

    private func number(of session: TerminalSession) -> Int {
        if let known = sessionNumbers[session.id] { return known }
        let next = (sessionNumbers.values.max() ?? 0) + 1
        sessionNumbers[session.id] = next
        return next
    }

    private func project(of session: TerminalSession) -> String {
        store.group(containing: session).map { store.project(of: $0).name } ?? ""
    }

    private static func state(_ session: TerminalSession) -> String {
        if case .needsInput = session.attention { return "waiting for the user" }
        switch session.activity {
        case .busy, .starting: return "working"
        case .idle: return session.attention == .done ? "finished" : "idle"
        case .exited: return "exited"
        }
    }

    /// A full path, or the name of a project in the project folders. Only existing folders.
    private func folderNamed(_ name: String) -> String? {
        var isDirectory: ObjCBool = false
        let path = name.expandingTilde
        if path.hasPrefix("/") {
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue ? path : nil
        }
        let wanted = Self.squash(name)
        for root in store.settings.projectRoots.map(\.expandingTilde) {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
            guard let match = entries.first(where: { Self.squash($0) == wanted }) else { continue }
            let full = (root as NSString).appendingPathComponent(match)
            if FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory), isDirectory.boolValue { return full }
        }
        return nil
    }

    /// The session a spoken name means: its own name first, then its project. nil when it could be several.
    func sessionNamed(_ name: String) -> TerminalSession? {
        let wanted = Self.squash(name)
        guard !wanted.isEmpty else { return nil }
        let named = store.allSessions.filter { Self.squash($0.displayName) == wanted }
        if named.count == 1 { return named[0] }
        let groups = store.groups.filter { Self.squash(store.project(of: $0).name) == wanted }
        return groups.count == 1 ? groups[0].focusedSession : nil
    }

    private static func squash(_ text: String) -> String {
        VoiceGrammar.normalize(text).replacingOccurrences(of: " ", with: "")
    }
}

/// Installed apps by spoken name.
enum AppFinder {
    private static let folders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                                  "/System/Applications/Utilities", "/System/Library/CoreServices/Applications",
                                  NSHomeDirectory() + "/Applications"]
    private static let nicknames = ["chrome": "googlechrome", "vscode": "visualstudiocode", "vs code": "visualstudiocode",
                                    "code": "visualstudiocode", "settings": "systemsettings", "word": "microsoftword",
                                    "excel": "microsoftexcel", "powerpoint": "microsoftpowerpoint", "zoom": "zoomus",
                                    "imessage": "messages", "text edit": "textedit",
                                    // How the transcriber hears Conch.
                                    "concat": "conch"]

    static func find(_ name: String) -> URL? {
        let spoken = VoiceGrammar.normalize(name)
        let key = nicknames[spoken] ?? spoken.replacingOccurrences(of: " ", with: "")
        guard !key.isEmpty else { return nil }
        if key == "finder" { return URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app") }
        // The copy already running, when there are two.
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.activationPolicy == .regular && squash($0.localizedName ?? "") == key
        })?.bundleURL { return running }
        for folder in folders {
            for entry in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where entry.hasSuffix(".app") {
                if squash(String(entry.dropLast(4))) == key { return URL(fileURLWithPath: folder).appendingPathComponent(entry) }
            }
        }
        return nil
    }

    private static func squash(_ text: String) -> String {
        VoiceGrammar.normalize(text).replacingOccurrences(of: " ", with: "")
    }
}
