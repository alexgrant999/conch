import AppKit
import Carbon.HIToolbox
import Combine

/// Voice, in two modes. Dictation types what you say, as you say it, wherever the cursor is. Voice control does what
/// you say: simple commands at once, the rest through Claude, which can move the mouse, type and run Conch's sessions.
@MainActor
final class VoiceControl: ObservableObject {
    static let shared = VoiceControl(store: .shared)

    enum Mode: Equatable {
        case off, dictating, controlling

        var shortcut: String { self == .dictating ? "⌃⌥D" : "⌃⌥V" }
    }

    @Published private(set) var mode = Mode.off
    /// What you are saying, or last said.
    @Published private(set) var transcript = ""
    /// What is happening, or Claude's answer.
    @Published private(set) var status = ""
    @Published private(set) var question: String?
    @Published private(set) var isWorking = false
    @Published private(set) var isProblem = false
    /// A phrase is being said right now.
    @Published private(set) var isHearing = false
    /// What Claude took the request to be. nil until it says, and for commands that do not need Claude.
    @Published private(set) var task: String?
    @Published private(set) var level: Float = 0
    @Published private(set) var ignoresMacSound = true

    /// Played instead of listening to the microphone, for the smoke test.
    var recording: URL?
    var panelView: NSView? { panel.window.contentView }

    let tools: VoiceTools
    private let store: SessionStore
    private let agent: VoiceAgent
    private let watch = UserInputWatch()
    private lazy var panel: VoicePanel = {
        let panel = VoicePanel(control: self)
        panel.onMove = { [weak self] in self?.card.follow() }
        return panel
    }()
    private(set) lazy var card = VoiceCard(settings: store.settings) { [weak self] in
        guard let window = self?.panel.window, window.isVisible else { return nil }
        return window.frame
    }
    private var looks: AnyCancellable?
    /// A SpeechListener. Typed loosely because it needs macOS 26.
    private var listener: AnyObject?
    private var starting: Task<Void, Never>?

    private var typing = LiveTyping()
    private var typingQueue: Task<Void, Never>?
    private var hasTyped = false
    private var isPasswordField = false
    /// Dictation was started from voice control, which "stop typing" goes back to.
    private var returnsToControl = false
    private var answer: CheckedContinuation<Bool, Never>?
    private var questionNumber = 0
    private var answeredAt = Date.distantPast
    private var stoppedMidPhrase = false
    /// Whether that stop had anything to stop.
    private var stoppedWork = false
    /// The Mac was reading aloud during this phrase, so its words may be the article's.
    private var isOverReader = false
    /// macOS lets Conch see the keyboard, so Esc works.
    private var seesEscape = true
    private var lastEscape = Date.distantPast
    private var startedByPress = false
    private var endsWhenDone = false
    private var idleTimer: Timer?
    private var hideTimer: Timer?
    private var appObserver: NSObjectProtocol?
    private var soundSetting: AnyCancellable?

    /// Listening stops by itself after this long without a word.
    private static let idleLimit: TimeInterval = 180
    private static let answerLimit: TimeInterval = 60

    init(store: SessionStore) {
        self.store = store
        tools = VoiceTools(store: store)
        agent = VoiceAgent(tools: tools)
        tools.note = { [weak self] in self?.show($0) }
        tools.ask = { [weak self] in await self?.askUser($0) ?? false }
        tools.named = { [weak self] in self?.task = $0 }
        tools.display = { [weak self] in self?.display($0) }
        tools.ownWindows = { [weak self] in self.map { [$0.panel.window, $0.card.window].filter(\.isVisible) } ?? [] }
        agent.onEvent = { [weak self] in self?.handle($0) }
        watch.onEvent = { [weak self] in self?.handle($0) }
        ignoresMacSound = store.settings.voiceIgnoresMacSound
        looks = store.settings.$voiceTextScale.dropFirst().map { _ in }.merge(with: store.settings.$voiceLook.dropFirst().map { _ in })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.card.refresh() } }
        soundSetting = store.settings.$voiceIgnoresMacSound.dropFirst().removeDuplicates()
            .sink { [weak self] on in MainActor.assumeIsolated { self?.filterMacSound(on) } }
    }

    // MARK: - Starting and stopping

    /// The shortcuts work in every app. Not for a test run, which would take them from the Conch in use.
    func registerShortcuts() {
        guard !ConchInfo.isIsolated else { return }
        for (mode, key) in [(Mode.controlling, kVK_ANSI_V), (.dictating, kVK_ANSI_D)] {
            GlobalHotKeys.shared.register(keyCode: key, modifiers: controlKey | optionKey) { [weak self] isDown, wasHeld in
                self?.shortcut(mode, isDown: isDown, wasHeld: wasHeld)
            }
        }
    }

    /// A tap turns the mode on or off. Holding it listens until you let go.
    private func shortcut(_ wanted: Mode, isDown: Bool, wasHeld: Bool) {
        if isDown {
            if mode == wanted {
                startedByPress = false
                end()
            } else {
                startedByPress = true
                start(wanted)
            }
        } else if startedByPress {
            startedByPress = false
            if mode == wanted, wasHeld { finishHeld() }
        }
    }

    func toggle(_ wanted: Mode) {
        if mode == wanted { end() } else { start(wanted) }
    }

    func start(_ wanted: Mode) {
        guard wanted != .off else { return end() }
        guard #available(macOS 26, *) else {
            return AppActions.showError("Voice needs macOS 26 or later", detail: "Conch uses the speech model built into macOS, which older versions do not have.")
        }
        hideTimer?.invalidate()
        transcript = ""
        task = nil
        isHearing = false
        isProblem = false
        endsWhenDone = false
        tools.resume()
        if wanted == .controlling, !allowControl() { return }
        seesEscape = (wanted == .controlling || MacInput.isAllowed) && watch.start()

        let wasListening = mode != .off
        isOverReader = false
        returnsToControl = mode == .controlling && wanted == .dictating
        if mode == .controlling, wanted == .dictating { stopActing(nil) }
        resetTyping()
        mode = wanted
        show(wasListening ? listeningText : "Starting")
        panel.show()
        if wanted == .controlling {
            do { try agent.warmUp(model: store.settings.voiceModel) } catch { return fail(error.localizedDescription) }
        }
        noteActivity()
        guard !wasListening else { return }

        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.caretMoved() }
        }
        let listener = SpeechListener(ignoresMacSound: ignoresMacSound)
        listener.onEvent = { [weak self] in self?.handle($0) }
        self.listener = listener
        starting = Task {
            do {
                try await listener.start(recording.map { .file($0) } ?? .microphone, hints: hints())
                guard self.listener === listener else { return listener.stop() }
                show(listener.filterFailed ? Self.filterFailedText : listeningText)
            } catch {
                guard self.listener === listener else { return }
                fail(error.localizedDescription)
            }
        }
    }

    private static let filterFailedText = "Listening, but this Mac's own sound could not be filtered out"

    /// The setting changed, maybe in the middle of a phrase.
    private func filterMacSound(_ on: Bool) {
        ignoresMacSound = on
        guard mode != .off, #available(macOS 26, *), let listener = listener as? SpeechListener else { return }
        do { try listener.filter(on) } catch { return fail(error.localizedDescription) }
        guard question == nil, !isWorking else { return }
        show(listener.filterFailed ? Self.filterFailedText : on ? "Ignoring sound from this Mac" : "Listening to sound from this Mac too")
    }

    private func allowControl() -> Bool {
        guard MacInput.isAllowed else {
            MacInput.askForAccess()
            fail("Conch needs permission to control this Mac. Turn it on for Conch in System Settings, Privacy & Security, Accessibility (Device Control and Data Access on some versions), then try again.")
            return false
        }
        // Without this there is no taking the mouse back, so no starting either.
        guard watch.start() else {
            CGRequestListenEventAccess()
            fail("Conch needs Input Monitoring so it can stop when you touch the mouse. Turn it on in System Settings, Privacy & Security, then try again.")
            return false
        }
        return true
    }

    /// Turns everything off: the microphone, the mouse and keyboard, and Claude.
    func end() {
        guard mode != .off || listener != nil else { return panel.hide() }
        tools.halt()
        settle(false)
        stopListening()
        agent.stop()
        watch.stop()
        idleTimer?.invalidate()
        mode = .off
        isWorking = false
        isHearing = false
        task = nil
        panel.hide()
    }

    private func stopListening() {
        starting?.cancel()
        starting = nil
        if #available(macOS 26, *) { (listener as? SpeechListener)?.stop() }
        listener = nil
        level = 0
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
        appObserver = nil
    }

    /// The held shortcut was let go: hear out the last words, then close once they are dealt with.
    private func finishHeld() {
        guard #available(macOS 26, *), let listener = listener as? SpeechListener else { return end() }
        endsWhenDone = true
        Task {
            await starting?.value
            // The end of the last word is still on its way from the microphone.
            await MacInput.pause(0.2)
            await listener.endPhrase()
            guard endsWhenDone, self.listener === listener else { return }
            await typingQueue?.value
            if mode == .dictating { return end() }
            stopListening()
            closeIfDone()
        }
    }

    private func closeIfDone() {
        guard endsWhenDone, listener == nil, !isWorking, question == nil else { return }
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.endsWhenDone, !self.isWorking else { return }
                self.end()
            }
        }
    }

    private func fail(_ message: String) {
        end()
        isProblem = true
        status = message
        transcript = ""
        panel.show()
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 9, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if self?.mode == .off { self?.panel.hide() } }
        }
    }

    private func noteActivity() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: Self.idleLimit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.mode != .off else { return }
                if self.isWorking || self.question != nil { self.noteActivity() } else { self.end() }
            }
        }
    }

    /// Names worth getting right: sessions, their projects and the folders you work in.
    private func hints() -> [String] {
        var names = [ConchInfo.appName, "Claude", "Codex"]
        names += store.groups.map { store.project(of: $0).name } + store.allSessions.compactMap(\.customName)
        names += store.settings.recentDirectories.map(\.lastPathComponentOrSelf)
        var seen = Set<String>()
        return names.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    private var listeningText: String {
        guard mode == .dictating else { return "Listening" }
        return seesEscape ? "Typing what you say"
            : "Typing what you say. Esc does not work until Conch is on in System Settings, Privacy & Security, Accessibility. Press \(mode.shortcut) to stop."
    }

    private func show(_ text: String) {
        isHearing = false
        status = text
        isProblem = false
    }

    // MARK: - Hearing

    @available(macOS 26, *)
    private func handle(_ event: SpeechListener.Event) {
        switch event {
        case .level(let value): level = value
        case .preparing(let text): show(text)
        case .failed(let message): fail(message)
        case .partial(let text):
            noteActivity()
            transcript = text
            isHearing = mode != .off
            hear(text, isFinal: false)
        case .phrase(let text):
            noteActivity()
            transcript = text
            isHearing = false
            hear(text, isFinal: true)
        }
    }

    /// Everything said comes through here, first as it is being said and then once more when it is finished.
    func hear(_ text: String, isFinal: Bool) {
        if mode != .off, heardOverReader(text, isFinal: isFinal) { return }
        switch mode {
        case .off: break
        case .dictating: dictate(text, isFinal: isFinal)
        case .controlling: isFinal ? command(text) : preview(text)
        }
    }

    /// Something is being read aloud. With the Mac's sound filtered out the words are yours, and only a stop is special.
    /// Without the filter they may be the article's, which must not be obeyed. True when the phrase is dealt with.
    private func heardOverReader(_ text: String, isFinal: Bool) -> Bool {
        // Dictating with the filter off is how you have it take down what is playing.
        if mode == .dictating, !ignoresMacSound { return false }
        let isReading = MacReader.isSpeaking
        guard isReading || isOverReader else { return false }
        if isReading, VoiceGrammar.stopsReader(text, isOnlyYou: filterWorks) {
            silenceReader()
        } else if filterWorks, !isOverReader {
            return false
        } else if isReading, !filterWorks {
            show("Your Mac is reading aloud. Press Esc to end it, or say stop reading.")
        }
        isOverReader = !isFinal
        if isFinal {
            stoppedMidPhrase = false
            typing = LiveTyping()
        }
        return true
    }

    private var filterWorks: Bool {
        guard ignoresMacSound, #available(macOS 26, *), let listener = listener as? SpeechListener else { return false }
        return !listener.filterFailed
    }

    /// False when the Mac was not reading anything aloud.
    @discardableResult
    private func silenceReader() -> Bool {
        guard MacReader.silence() else { return false }
        if mode == .controlling { stopActing(nil) }
        show("Stopped reading")
        return true
    }

    private func preview(_ text: String) {
        if VoiceGrammar.isStop(text) || (question != nil && VoiceGrammar.answer(text) == false) {
            // Stop does not wait for the end of the phrase.
            guard !stoppedMidPhrase else { return }
            stoppedMidPhrase = true
            stoppedWork = isWorking || question != nil
            if question != nil { settle(false) } else { stopActing("Stopped") }
        } else if question == nil, let words = VoiceGrammar.liveTyping(text) {
            type(words, isFinal: false)
        }
    }

    private func command(_ text: String) {
        let alreadyStopped = stoppedMidPhrase
        stoppedMidPhrase = false
        // "Stop reading" with nothing going on can only mean the listening.
        if VoiceGrammar.endsVoice(text), question == nil, !isWorking, !(alreadyStopped && stoppedWork) { return end() }
        if question != nil {
            if let yes = VoiceGrammar.answer(text) { return settle(yes) }
            // Something else entirely: that is not a yes, and it is the next request.
            settle(false)
        }
        if alreadyStopped, VoiceGrammar.isStop(text) || VoiceGrammar.answer(text) == false { return }
        if !isWorking { task = nil }
        if let words = VoiceGrammar.liveTyping(text) {
            tools.resume()
            show("Typing")
            return type(words, isFinal: true)
        }
        Task {
            if let command = VoiceGrammar.parse(text), await run(command) { return }
            await askClaude(text)
        }
    }

    /// False when the command turns out not to fit, such as an app that is not there. Claude then gets the phrase.
    private func run(_ command: VoiceCommand) async -> Bool {
        switch command {
        case .stop:
            stopActing("Stopped")
            return true
        case .endControl:
            end()
            return true
        case .textSize(let step):
            // With no card on screen this is about something else, which Claude can work out.
            guard card.isVisible else { return false }
            store.settings.stepVoiceText(step)
            show("Text \(Int((store.settings.voiceTextScale * 100).rounded()))%")
            return true
        case .closeCard:
            guard card.isVisible else { return false }
            card.hide()
            show(listeningText)
            return true
        case .startDictation:
            start(.dictating)
            return true
        default:
            break
        }
        // Claude is in the middle of something, so this is more likely a correction to that.
        if isWorking { return false }
        tools.resume()
        switch command {
        // Handled before this: the ones above, typing while it is still being said.
        case .stop, .endControl, .startDictation, .type, .textSize, .closeCard: break
        case .key(let name):
            guard let combo = KeyCombo(name) else { return false }
            show("Pressing \(name)")
            await MacInput.press(combo)
        case .scroll(let direction, let amount):
            show("Scrolling \(direction.rawValue)")
            await tools.pointAtFrontWindow()
            let lines = switch amount { case .little: 4; case .normal: 14; case .lot: 45; case .end: 600 }
            await MacInput.scroll(direction, lines: lines)
        case .open(let name):
            if AppFinder.find(name) != nil {
                show("Opening \(name)")
                return await tools.openApp(name)
            }
            guard let session = tools.sessionNamed(name) else { return false }
            show("Showing \(session.displayName)")
            AttentionJump.show(session, store: store)
            await showConch()
        case .click(let label), .pointAt(let label):
            guard let item = await tools.freshSnapshot().match(label), let frame = await ScreenReader.currentFrame(of: item) else { return false }
            show(item.label)
            await MacInput.move(to: CGPoint(x: frame.midX, y: frame.midY))
            if case .click = command { await MacInput.click() }
        case .clickHere(let kind):
            show("Clicking")
            await MacInput.click(kind)
        case .nudge(let direction, let points):
            var target = MacInput.pointer
            switch direction {
            case .up: target.y -= CGFloat(points)
            case .down: target.y += CGFloat(points)
            case .left: target.x -= CGFloat(points)
            case .right: target.x += CGFloat(points)
            }
            show("Moving the mouse")
            await MacInput.move(to: target)
        case .nextSession:
            store.selectAdjacentSession(1)
            await showConch()
        case .previousSession:
            store.selectAdjacentSession(-1)
            await showConch()
        case .nextWaiting:
            if AttentionJump.next(store: store) != nil { await showConch() }
        }
        closeIfDone()
        return true
    }

    private func showConch() async {
        guard await !tools.bringConchForward() else { return }
        status = VoiceTools.stayedBehind
        isProblem = true
    }

    // MARK: - The pill and the card

    var pillText: VoicePillText {
        .from(question: question, isWorking: isWorking, isHearing: isHearing, isProblem: isProblem,
              isIdle: status == listeningText || mode == .off, task: task, status: status, transcript: transcript)
    }

    private func display(_ result: VoiceResult?) {
        if let result { card.show(result) } else { card.hide() }
    }

    /// Puts the pill in a state without the microphone or Claude, for the smoke test.
    func pose(_ mode: Mode, status: String, transcript: String = "", task: String? = nil, question: String? = nil,
              isWorking: Bool = false, isHearing: Bool = false, isProblem: Bool = false) {
        (self.mode, self.status, self.transcript, self.task) = (mode, status, transcript, task)
        (self.question, self.isWorking, self.isHearing, self.isProblem) = (question, isWorking, isHearing, isProblem)
    }

    /// The Stop button.
    func stopTask() { stopActing("Stopped") }

    // MARK: - Claude

    private func askClaude(_ text: String) async {
        tools.resume()
        tools.heard = text
        isWorking = true
        show("Thinking")
        let screen = await tools.freshSnapshot().description
        // Stopped, or turned off, while the window was being read.
        guard mode == .controlling, !tools.isHalted else {
            isWorking = agent.isWorking
            return
        }
        do {
            try agent.send(text, screen: screen, sessions: tools.sessionList(), model: store.settings.voiceModel)
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func handle(_ event: VoiceAgent.Event) {
        guard mode == .controlling else { return }
        switch event {
        case .working:
            isWorking = true
        case .said(let text):
            show(VoiceGrammar.normalize(text) == "not for me" ? "Did not think that was for me. Say it again if it was." : text)
        case .finished(let error):
            isWorking = false
            noteActivity()
            if let error {
                status = error
                isProblem = true
            }
            closeIfDone()
        case .exited(let reason):
            isWorking = false
            settle(false)
            status = reason
            isProblem = true
            closeIfDone()
        }
    }

    /// Stops what is being done and keeps listening. The tools stop first, so nothing more happens on screen while
    /// Claude hears about it.
    private func stopActing(_ message: String?) {
        tools.halt()
        settle(false)
        agent.interrupt()
        isWorking = false
        if let message { show(message) }
        closeIfDone()
    }

    // MARK: - Questions

    private func askUser(_ text: String) async -> Bool {
        guard mode == .controlling else { return false }
        settle(false)
        question = text
        panel.show()
        NSSound(named: "Tink")?.play()
        questionNumber += 1
        let number = questionNumber
        Task {
            await MacInput.pause(Self.answerLimit)
            if questionNumber == number { settle(false) }
        }
        return await withCheckedContinuation { answer = $0 }
    }

    /// Answers the open question, if there is one.
    func settle(_ yes: Bool) {
        guard let answer else { return }
        self.answer = nil
        question = nil
        answeredAt = Date()
        show(yes ? "OK" : "Not doing that")
        answer.resume(returning: yes)
    }

    // MARK: - You take over

    private func handle(_ event: UserInputWatch.Event) {
        if event == .escape {
            let isSecond = Date().timeIntervalSince(lastEscape) < 0.6
            lastEscape = Date()
            let silenced = silenceReader()
            if isSecond { return end() }
            if silenced { return }
            if mode == .controlling, isWorking || question != nil { return stopActing("Stopped") }
            if card.isVisible { card.hide() }
            return
        }
        if event != .movedMouse { caretMoved() }
        // Answering a question means moving the mouse, and so does pointing at something before Claude has begun.
        guard mode == .controlling, isWorking, tools.hasActed, question == nil,
              Date().timeIntervalSince(answeredAt) > 1.5 else { return }
        stopActing("You took over")
    }

    // MARK: - Typing

    private func dictate(_ text: String, isFinal: Bool) {
        switch DictationExit.match(text) {
        case .yes(let before) where isFinal:
            // Also takes back any of the closing words that were typed before they were recognised.
            type(before, isFinal: true)
            Task {
                await typingQueue?.value
                guard mode == .dictating else { return }
                if returnsToControl { start(.controlling) } else { end() }
            }
            return
        case .yes, .maybe:
            if !isFinal { return }
        case .no:
            break
        }
        type(text, isFinal: isFinal)
    }

    private func type(_ text: String, isFinal: Bool) {
        // One space between phrases, none at the start or where you have since put the cursor.
        let target = (hasTyped && mode == .dictating && !text.isEmpty ? " " : "") + text
        let edit = isFinal ? typing.finish(target) : typing.update(target)
        let isFirst = isFinal || typing.typed.count == edit.insert.count
        let queue = typingQueue
        typingQueue = Task {
            await queue?.value
            if isFirst { await checkField() }
            await apply(edit)
        }
        if isFinal {
            typing.resetAnchor()
            hasTyped = true
        }
    }

    private func checkField() async {
        guard MacInput.isAllowed else { return isPasswordField = false }
        isPasswordField = await ScreenReader.focusedTarget().isPassword
    }

    private func apply(_ edit: LiveTyping.Edit) async {
        guard mode != .off, !edit.isEmpty else { return }
        // Spoken words in a password field would be shown in the panel and are never what is meant.
        if isPasswordField { return show("Not typing into a password field") }
        if let session = Self.focusedTerminal(in: store) {
            session.send(text: String(repeating: "\u{7f}", count: edit.delete) + edit.insert)
            return
        }
        guard MacInput.isAllowed else {
            MacInput.askForAccess()
            return fail("To type in other apps, turn Conch on in System Settings, Privacy & Security, Accessibility. Dictating into Conch's own sessions works without it.")
        }
        await MacInput.backspace(edit.delete)
        await MacInput.type(edit.insert)
    }

    /// The Conch pane that has the keyboard. It gets text directly, which needs no permission.
    private static func focusedTerminal(in store: SessionStore) -> TerminalSession? {
        guard NSApp.isActive, let view = NSApp.keyWindow?.firstResponder as? ConchTerminalView else { return nil }
        return store.allSessions.first { $0.view === view }
    }

    private func caretMoved() {
        typing.loseAnchor()
        hasTyped = false
    }

    private func resetTyping() {
        typing = LiveTyping()
        hasTyped = false
    }
}
