import Foundation

/// Turns a transcript that keeps being revised into typing: what to delete from the end and what to add. Pure.
///
/// Words are typed once two updates in a row agree on them, so the transcriber's first guesses mostly never reach
/// the screen. The final text then corrects whatever is left.
struct LiveTyping {
    struct Edit: Equatable {
        var delete: Int
        var insert: String
        var isEmpty: Bool { delete == 0 && insert.isEmpty }
    }

    /// What this phrase has typed so far.
    private(set) var typed = ""
    private var previous = ""

    /// A new guess at the phrase so far.
    mutating func update(_ text: String) -> Edit {
        let agreed = Self.wholeWords(text.commonPrefix(with: previous), of: text)
        previous = text
        // A guess that got shorter is usually about to grow back. Leave corrections to the final text.
        guard agreed.count > typed.count, agreed.hasPrefix(typed) else { return Edit(delete: 0, insert: "") }
        return move(to: agreed)
    }

    /// The phrase is done and will not change. The next update starts a new phrase.
    mutating func finish(_ text: String) -> Edit {
        let edit = move(to: text)
        typed = ""
        previous = ""
        return edit
    }

    /// The caret moved, or another app came forward, so what was typed can no longer be corrected. The rest of the
    /// phrase carries on from here.
    private(set) var isAnchored = true
    mutating func loseAnchor() { isAnchored = false }
    mutating func resetAnchor() { isAnchored = true }

    private mutating func move(to target: String) -> Edit {
        let common = typed.commonPrefix(with: target)
        var edit = Edit(delete: typed.count - common.count, insert: String(target.dropFirst(common.count)))
        if !isAnchored, edit.delete > 0 {
            // Only ever add: the same number of characters in is close enough to where the old text ended.
            edit = Edit(delete: 0, insert: String(target.dropFirst(typed.count)))
        }
        typed = target
        return edit
    }

    /// Cuts back to the last word that is certainly complete: one followed by a space in `text`.
    private static func wholeWords(_ prefix: String, of text: String) -> String {
        if prefix.count < text.count {
            let next = text[text.index(text.startIndex, offsetBy: prefix.count)]
            if next == " " { return prefix }
        }
        guard let space = prefix.lastIndex(of: " ") else { return "" }
        return String(prefix[..<space])
    }
}

/// Holds back the words that end dictation, so "stop dictation" is not typed on the way to being recognised.
enum DictationExit {
    enum Match: Equatable {
        case no
        /// Could still turn into one.
        case maybe
        /// Ends dictation. The text is what was said before it in the same breath, "" when nothing was.
        case yes(before: String)
    }

    /// Nobody says these about anything else, so they count without a break before them.
    private static let unmistakable = ["stop typing", "stop dictation", "stop dictating", "end dictation"]

    static func match(_ phrase: String) -> Match {
        let last = VoiceGrammar.lastSentence(phrase)
        if last == "stop" || VoiceGrammar.endPhrases.contains(last) { return .yes(before: dropLastSentence(phrase)) }
        let text = VoiceGrammar.normalize(phrase)
        for ending in unmistakable where text.hasSuffix(" " + ending) {
            let words = phrase.split(separator: " ")
            return .yes(before: words.dropLast(2).joined(separator: " "))
        }
        return !text.isEmpty && VoiceGrammar.endPhrases.contains { $0.hasPrefix(text) } ? .maybe : .no
    }

    private static func dropLastSentence(_ phrase: String) -> String {
        let breaks = ".!?,;"
        let trimmed = phrase.trimmingCharacters(in: CharacterSet(charactersIn: breaks + " "))
        guard let index = trimmed.lastIndex(where: { breaks.contains($0) }) else { return "" }
        let before = trimmed[...index]
        return String(trimmed[index] == "," || trimmed[index] == ";" ? before.dropLast() : before)
    }
}

/// Finds the end of a phrase from loudness alone. The transcriber's own updates come in bursts about a second apart,
/// too coarse for that, and asking it to finish in the middle of a word garbles the word. Pure.
struct PauseDetector {
    /// Quiet for this long after speech ends the phrase.
    var pause: TimeInterval = 0.7
    private var floor: Float = 0.003
    private var spoke = false
    private var quietFor: TimeInterval = 0
    private var loudFor: TimeInterval = 0
    private var recent: Float = 0

    /// True once per phrase, when it ends.
    mutating func hear(level: Float, for duration: TimeInterval) -> Bool {
        // A microphone starts with a moment of pure silence. That is not how quiet the room is.
        guard level > 0.00005 else { return quiet(for: duration) }
        recent += (level - recent) * 0.05
        // Falls to a quieter room at once and creeps up to a louder one, but never while someone is talking.
        if level < floor { floor = max(level, 0.0005) } else if !spoke { floor += (min(level, 0.02) - floor) * 0.02 }
        if level > max(floor * 3, 0.004) {
            loudFor += duration
            quietFor = 0
            // A click or a key press is shorter than any word.
            if loudFor >= 0.12 { spoke = true }
            return false
        }
        return quiet(for: duration)
    }

    /// The phrase was ended for another reason, so what sounded like speech is the room.
    mutating func takeAsRoom() {
        floor = min(max(floor, recent), 0.02)
        spoke = false
        loudFor = 0
        quietFor = 0
    }

    private mutating func quiet(for duration: TimeInterval) -> Bool {
        loudFor = 0
        quietFor += duration
        guard spoke, quietFor >= pause else { return false }
        spoke = false
        return true
    }
}
