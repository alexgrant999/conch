import Foundation

/// What a whole spoken phrase asks for when it is simple enough to do without Claude. Pure, no UI.
enum VoiceCommand: Equatable {
    /// Stop whatever is being done, keep listening.
    case stop
    case endControl
    case startDictation
    case type(String)
    /// A key combination `KeyCombo` can parse, such as "cmd+shift+t".
    case key(String)
    case scroll(ScrollDirection, amount: ScrollAmount)
    /// An app or a Conch session, whichever matches the name.
    case open(String)
    /// An element on screen by its label.
    case click(String)
    case clickHere(MouseClick)
    case nudge(ScrollDirection, points: Int)
    case pointAt(String)
    case nextSession, previousSession, nextWaiting
    /// The result card. Only means that while one is showing.
    case textSize(Int)
    case closeCard
}

enum ScrollDirection: String { case up, down, left, right }
enum ScrollAmount: String { case little, normal, lot, end }
enum MouseClick: String { case single, double, right }

enum VoiceGrammar {
    /// The command when the whole phrase is one, nil when Claude should work out what it means. Anything with more
    /// to it ("open Safari and search for flights") has to come back nil, so names are capped and may not chain.
    static func parse(_ phrase: String) -> VoiceCommand? {
        let spoken = stripped(phrase)
        let text = normalize(spoken)
        guard !text.isEmpty else { return nil }
        if isStop(spoken) { return .stop }
        if let fixed = fixed[text] { return fixed }
        if let scroll = scroll(text) { return scroll }
        if let nudge = nudge(text) { return nudge }

        // Typed text keeps the capitals and punctuation the transcriber gave it.
        if let rest = remainder(of: spoken, after: ["type"]) { return .type(rest) }
        if let rest = remainder(of: text, after: ["press", "hit"]) {
            return KeyCombo(spoken: rest).map { .key($0.description) } ?? name(rest).map { .click($0) }
        }
        if let rest = remainder(of: text, after: ["open", "launch", "switch to", "go to", "show me", "show"]) {
            return name(rest).map { .open($0) }
        }
        if let rest = remainder(of: text, after: ["click on", "click", "tap on", "tap"]) {
            return name(rest).map { .click($0) }
        }
        if let rest = remainder(of: text, after: ["move the mouse to", "move mouse to", "point at", "point to"]) {
            return name(rest).map { .pointAt($0) }
        }
        return nil
    }

    /// Checked while the phrase is still being spoken. Counts when it is the last thing said, so "open Notes, no, stop"
    /// stops too.
    static func isStop(_ phrase: String) -> Bool {
        let text = lastSentence(phrase)
        if ["stop", "stop it", "stop that", "stop now", "cancel", "cancel that", "never mind", "nevermind", "abort",
            "wait stop", "stop stop", "stop stop stop", "no stop"].contains(text) { return true }
        // "Stop scrolling", "stop reading": whatever it is doing. "Stop listening" turns voice off instead.
        let words = text.split(separator: " ")
        return words.count == 2 && words[0] == "stop" && words[1].hasSuffix("ing") && words[1] != "listening"
    }

    /// For while the Mac reads aloud. Its words run into yours, so a stop at the end counts without a break before it.
    /// - isOnlyYou: the Mac's sound is filtered out, so a phrase that merely ends in "stop" is not one.
    static func stopsReader(_ phrase: String, isOnlyYou: Bool = false) -> Bool {
        if isStop(phrase) || endsVoice(phrase) { return true }
        guard !isOnlyYou else { return false }
        let text = " " + normalize(phrase)
        return text.hasSuffix(" stop") || text.hasSuffix(" stop it")
            || (text + " ").contains(" stop reading ")
    }

    /// Ways people say they are done with voice itself.
    private static let voiceWords = ["typing", "dictating", "dictation", "listening", "reading", "writing", "recording",
                                     "transcribing", "talking", "hearing"]
    static let endPhrases = ["stop", "end", "finish"].flatMap { verb in voiceWords.map { "\(verb) \($0)" } }

    static func endsVoice(_ phrase: String) -> Bool { endPhrases.contains(lastSentence(phrase)) }

    /// The last sentence or clause, normalized and without polite openers.
    static func lastSentence(_ phrase: String) -> String {
        let parts = phrase.split(whereSeparator: { ".!?,;".contains($0) }).map { normalize(stripped(String($0))) }
        return parts.last { !$0.isEmpty } ?? ""
    }

    static func answer(_ phrase: String) -> Bool? {
        let text = normalize(phrase)
        if ["yes", "yeah", "yep", "yes please", "do it", "go ahead", "confirm", "ok do it", "yes do it", "sure",
            "allow", "yes go ahead"].contains(text) { return true }
        if ["no", "nope", "dont", "do not", "no dont", "no thanks", "deny"].contains(text) || isStop(text) { return false }
        return nil
    }

    /// Text after "type" while the phrase is still being spoken. nil when it is not a typing phrase.
    static func liveTyping(_ phrase: String) -> String? { remainder(of: stripped(phrase), after: ["type"]) }

    private static let fixed: [String: VoiceCommand] = [
        "stop listening": .endControl, "stop voice control": .endControl, "turn off voice control": .endControl,
        "goodbye": .endControl, "thats all": .endControl,
        "dictate": .startDictation, "start dictation": .startDictation, "start dictating": .startDictation,
        "start typing": .startDictation, "take dictation": .startDictation,
        "undo": .key("cmd+z"), "undo that": .key("cmd+z"), "redo": .key("cmd+shift+z"),
        "copy": .key("cmd+c"), "copy that": .key("cmd+c"), "cut": .key("cmd+x"), "paste": .key("cmd+v"),
        "select all": .key("cmd+a"), "save": .key("cmd+s"), "new tab": .key("cmd+t"), "find": .key("cmd+f"),
        "go back": .key("cmd+["), "go forward": .key("cmd+]"), "refresh": .key("cmd+r"), "reload": .key("cmd+r"),
        "next tab": .key("ctrl+tab"), "previous tab": .key("ctrl+shift+tab"),
        "page down": .key("pagedown"), "page up": .key("pageup"),
        "click": .clickHere(.single), "click here": .clickHere(.single), "click it": .clickHere(.single),
        "double click": .clickHere(.double), "right click": .clickHere(.right),
        "bigger text": .textSize(1), "larger text": .textSize(1), "make the text bigger": .textSize(1),
        "make it bigger": .textSize(1), "text bigger": .textSize(1), "bigger": .textSize(1),
        "smaller text": .textSize(-1), "make the text smaller": .textSize(-1), "make it smaller": .textSize(-1),
        "text smaller": .textSize(-1), "smaller": .textSize(-1),
        "close the card": .closeCard, "close card": .closeCard, "close that": .closeCard, "hide that": .closeCard,
        "close the results": .closeCard, "hide the results": .closeCard, "close it": .closeCard, "hide it": .closeCard,
        "next session": .nextSession, "previous session": .previousSession, "last session": .previousSession,
        "next waiting": .nextWaiting, "next waiting session": .nextWaiting, "who needs me": .nextWaiting,
    ]

    private static func scroll(_ text: String) -> VoiceCommand? {
        guard var rest = remainder(of: text, after: ["keep scrolling", "scroll"]) else { return nil }
        if rest == "to the top" || rest == "to top" { return .scroll(.up, amount: .end) }
        if rest == "to the bottom" || rest == "to bottom" { return .scroll(.down, amount: .end) }
        var amount = ScrollAmount.normal
        for (suffix, value) in [(" a little bit", ScrollAmount.little), (" a little", .little), (" a bit", .little),
                                (" a lot", .lot), (" more", .normal)] where rest.hasSuffix(suffix) {
            rest.removeLast(suffix.count)
            amount = value
            break
        }
        return ScrollDirection(rawValue: rest).map { .scroll($0, amount: amount) }
    }

    private static func nudge(_ text: String) -> VoiceCommand? {
        guard let rest = remainder(of: text, after: ["move the mouse", "move mouse", "mouse", "move the cursor"]) else { return nil }
        let words = rest.split(separator: " ").map(String.init)
        guard let first = words.first, let direction = ScrollDirection(rawValue: first) else { return nil }
        switch words.dropFirst().joined(separator: " ") {
        case "": return .nudge(direction, points: 120)
        case "a little", "a bit", "a little bit": return .nudge(direction, points: 30)
        case "a lot": return .nudge(direction, points: 400)
        case let tail:
            let count = tail.split(separator: " ").first.flatMap { Int($0) }
            return count.map { .nudge(direction, points: min(max($0, 1), 4000)) }
        }
    }

    /// A short name with nothing chained on. "Safari and search for" is a task, not an app.
    private static func name(_ text: String) -> String? {
        var words = text.split(separator: " ").map(String.init)
        if let first = words.first, ["the", "my"].contains(first), words.count > 1 { words.removeFirst() }
        if let last = words.last, ["app", "button", "session", "link", "tab"].contains(last), words.count > 1 { words.removeLast() }
        let joiners: Set<String> = ["and", "then", "in", "with", "for", "to", "from", "that", "which", "where", "it"]
        // "Sign in" ends in one and chains nothing.
        let chained = words.count == 2 ? Array(words.dropLast()) : words
        guard !words.isEmpty, words.count <= 4, joiners.isDisjoint(with: chained) else { return nil }
        return words.joined(separator: " ")
    }

    private static func remainder(of text: String, after prefixes: [String]) -> String? {
        for prefix in prefixes where text.count > prefix.count + 1 && text.lowercased().hasPrefix(prefix + " ") {
            let rest = text.dropFirst(prefix.count + 1).trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? nil : rest
        }
        return nil
    }

    /// Drops the polite words people open with, keeping the rest exactly as transcribed.
    private static func stripped(_ phrase: String) -> String {
        var text = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            for lead in ["okay", "ok", "please", "hey conch", "conch", "hey concat", "concat", "now", "um", "uh", "can you", "could you"] {
                guard text.count > lead.count, text.lowercased().hasPrefix(lead) else { continue }
                let next = text[text.index(text.startIndex, offsetBy: lead.count)]
                guard next == " " || next == "," else { continue }
                text = String(text.dropFirst(lead.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
                changed = true
            }
        }
        return text
    }

    /// Lowercase words with single spaces. Apostrophes go ("that's" is "thats"), other punctuation is a space.
    static func normalize(_ text: String) -> String {
        var out = ""
        for character in text.lowercased() {
            if character == "'" || character == "\u{2019}" { continue }
            out.append(character.isLetter || character.isNumber || character == "+" ? character : " ")
        }
        return out.split(separator: " ").joined(separator: " ")
    }
}

/// A key press: "cmd+shift+t", or spoken "command shift T".
struct KeyCombo: Equatable, CustomStringConvertible {
    var modifiers: Set<Modifier>
    /// A name in `codes`, or a single character.
    var key: String

    enum Modifier: String, CaseIterable { case cmd, ctrl, opt, shift, fn }

    static let codes: [String: UInt16] = [
        "return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53, "forwarddelete": 117,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
        "f11": 103, "f12": 111,
    ]
    private static let aliases: [String: String] = [
        "enter": "return", "esc": "escape", "backspace": "delete", "spacebar": "space", "spc": "space",
        "pgup": "pageup", "pgdn": "pagedown", "arrowup": "up", "arrowdown": "down", "arrowleft": "left",
        "arrowright": "right", "period": ".", "dot": ".", "comma": ",", "slash": "/", "plus": "+", "minus": "-",
        "equals": "=",
    ]
    private static let modifierNames: [String: Modifier] = [
        "cmd": .cmd, "command": .cmd, "meta": .cmd, "super": .cmd, "ctrl": .ctrl, "control": .ctrl,
        "opt": .opt, "option": .opt, "alt": .opt, "shift": .shift, "fn": .fn,
    ]

    init?(_ text: String) {
        self.init(parts: text.lowercased().split(separator: "+", omittingEmptySubsequences: true).map {
            $0.trimmingCharacters(in: .whitespaces)
        })
    }

    init?(spoken: String) {
        let text = VoiceGrammar.normalize(spoken)
            .replacingOccurrences(of: "page up", with: "pageup")
            .replacingOccurrences(of: "page down", with: "pagedown")
            .replacingOccurrences(of: "forward delete", with: "forwarddelete")
            .replacingOccurrences(of: " arrow", with: "")
        self.init(parts: text.split(whereSeparator: { $0 == " " || $0 == "+" }).map(String.init).filter { $0 != "key" && $0 != "the" })
    }

    private init?(parts: [String]) {
        guard let last = parts.last else { return nil }
        var modifiers: Set<Modifier> = []
        for part in parts.dropLast() {
            guard let modifier = Self.modifierNames[part] else { return nil }
            modifiers.insert(modifier)
        }
        let key = Self.aliases[last] ?? last
        guard Self.codes[key] != nil || key.count == 1 else { return nil }
        self.modifiers = modifiers
        self.key = key
    }

    var description: String {
        (Modifier.allCases.filter(modifiers.contains).map(\.rawValue) + [key]).joined(separator: "+")
    }
}
