import AppKit

/// Smoke checks 40 and 41: the voice pill and the result card. 42 is part of 34, which needs Claude.
extension SmokeTest {
    func checkPillText() {
        func text(question: String? = nil, isWorking: Bool = false, isHearing: Bool = false, isProblem: Bool = false,
                  isIdle: Bool = false, task: String? = nil, status: String = "Listening", transcript: String = "") -> VoicePillText {
            .from(question: question, isWorking: isWorking, isHearing: isHearing, isProblem: isProblem, isIdle: isIdle,
                  task: task, status: status, transcript: transcript)
        }
        let said = "run the tests"
        let cases: [(String, VoicePillText, VoicePillText)] = [
            ("idle", text(isIdle: true, transcript: said), .init(title: "Listening")),
            ("hearing", text(isHearing: true, transcript: said), .init(title: said)),
            ("hearing after a problem", text(isHearing: true, isProblem: true, status: "Claude stopped.", transcript: said), .init(title: said)),
            ("thinking", text(isWorking: true, status: "Thinking", transcript: said), .init(title: said, detail: "Thinking")),
            ("working", text(isWorking: true, task: "Run the tests", status: "Typing", transcript: said), .init(title: "Run the tests", detail: "Typing")),
            ("asking", text(question: "Send?", isWorking: true, task: "Reply", transcript: said), .init(title: "Send?", detail: "Or say yes or no")),
            ("done", text(task: "Run the tests", status: "They passed.", transcript: said), .init(title: "They passed.")),
            ("own command", text(status: "Scrolling down", transcript: "scroll down"), .init(title: "Scrolling down", detail: "scroll down")),
            ("problem", text(isProblem: true, status: "The microphone went away.", transcript: said), .init(title: "The microphone went away.")),
        ]
        var failures = cases.filter { $0.1 != $0.2 }.map { "\($0.0): \($0.1)" }

        let markdown = """
            Two flights **fit**.
            Both are direct.

            ## Morning
            - Qantas, [book](https://example.com)
              - window seat
            2. Virgin
            | Airline | Price |
            |---|:-:|
            | Qantas | $420 |
            | Virgin |
            ```
            a | b
            ```
            """
        let expected: [VoiceBlock] = [
            .paragraph("Two flights **fit**.\nBoth are direct."), .heading("Morning"),
            .item(marker: "•", text: "Qantas, [book](https://example.com)", level: 0), .item(marker: "•", text: "window seat", level: 1),
            .item(marker: "2.", text: "Virgin", level: 0),
            .table([["Airline", "Price"], ["Qantas", "$420"], ["Virgin", ""]]), .code("a | b"),
        ]
        let parsed = VoiceBlock.parse(markdown)
        if parsed != expected { failures.append("markdown \(parsed)") }
        for (phrase, command) in [("Bigger text.", VoiceCommand.textSize(1)), ("Make the text smaller", .textSize(-1)), ("Close the card", .closeCard)]
        where VoiceGrammar.parse(phrase) != command { failures.append(phrase) }
        record("40 voice pill text", failures.isEmpty, failures.joined(separator: "; "))
    }

    /// The card through the tool Claude uses: shown, resized with its text, out of Claude's reach, closed.
    func checkCard() async {
        let name = "41 voice card"
        let settings = store.settings
        let control = VoiceControl(store: store)
        defer {
            control.card.hide()
            control.pose(.off, status: "")
            settings.voiceTextScale = 1
            settings.voiceLook = .system
        }
        let text = """
            Both are direct and leave on **Friday**.

            | Airline | Leaves | Price |
            |---|---|---|
            | Qantas | 9:40 am | $420 |
            | Virgin | 1:15 pm | $385 |

            - Virgin is cheaper, but lands after the shops close
            - Qantas includes a bag, [details](https://example.com)
            """
        let reply = await control.tools.call("show", ["title": "Flights to Bali", "text": text])
        let card = control.card
        let small = card.window.frame
        saveView(card.window.contentView, "card")
        _ = await control.tools.call("show", ["text_size": "bigger"])
        _ = await control.tools.call("show", ["text_size": "bigger", "look": "dark"])
        let grew = await waitUntil(2) { card.window.frame.height > small.height && card.window.appearance?.name == .darkAqua }
        saveView(card.window.contentView, "card-bigger")
        let isOwn = control.tools.ownWindows().contains(card.window)
        _ = await control.tools.call("show", ["title": "Long", "text": String(repeating: "A line of text.\n\n", count: 400)])
        let area = card.window.screen?.visibleFrame ?? .infinite
        let fits = area.contains(card.window.frame)
        let empty = await control.tools.call("show", [:])
        _ = await control.tools.call("show", ["close": true])
        let ok = !reply.isError && small.width == 560 && grew && isOwn && fits && empty.isError && !card.isVisible
        record(name, ok, "\(reply.text) \(small.size), grew \(grew), out of reach \(isOwn), long one fits \(fits), closed \(!card.isVisible)")

        guard ProcessInfo.processInfo.environment["CONCH_VOICE_SHOTS"] != nil else { return }
        settings.voiceTextScale = 1
        settings.voiceLook = .dark
        let said = "run the tests in playday and tell me if they pass"
        control.pose(.controlling, status: "Listening")
        await savePill(control, "listening")
        control.pose(.controlling, status: "Listening", transcript: said, isHearing: true)
        await savePill(control, "hearing")
        control.pose(.controlling, status: "Showing zsh", transcript: said, task: "Run the playday tests", isWorking: true)
        await savePill(control, "working")
        control.pose(.controlling, status: "Showing zsh", task: "Run the playday tests", question: "Run “npm test” in zsh?", isWorking: true)
        await savePill(control, "question")
        control.pose(.off, status: "Conch needs Input Monitoring so it can stop when you touch the mouse. Turn it on in System Settings, Privacy & Security, then try again.", isProblem: true)
        await savePill(control, "problem")
        settings.voiceTextScale = 2
        control.pose(.controlling, status: "Showing zsh", transcript: said, task: "Run the playday tests", isWorking: true)
        await savePill(control, "working-200")
    }

    private func savePill(_ control: VoiceControl, _ name: String) async {
        await pause(0.1)
        guard let view = control.panelView else { return }
        view.setFrameSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        saveView(view, "pill-\(name)")
    }

    private func saveView(_ view: NSView?, _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["CONCH_VOICE_SHOTS"], let view,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
}
