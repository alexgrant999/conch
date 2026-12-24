import AppKit
import SwiftUI

/// Something Claude puts on screen for you to read: a list, a comparison, an answer too long for the pill.
struct VoiceResult: Equatable {
    var title: String
    /// Light Markdown.
    var text: String

    static let longest = 20_000
}

/// The card under the pill. Stays until you close it, also when voice is turned off, and can be dragged and resized.
@MainActor
final class VoiceCard: NSObject, NSWindowDelegate {
    let window: NSPanel
    private(set) var result: VoiceResult?
    private let settings: AppSettings
    private let pill: () -> NSRect?
    /// Where Conch last put it. Anywhere else means you moved it, and it stays there.
    private var placed: NSRect?
    private var isPlacing = false

    init(settings: AppSettings, pill: @escaping () -> NSRect?) {
        self.settings = settings
        self.pill = pill
        window = VoicePanel.floatingPanel(NSRect(x: 0, y: 0, width: 560, height: 300), label: "Conch voice result", resizable: true)
        super.init()
        window.contentMinSize = NSSize(width: 320, height: 140)
        window.delegate = self
    }

    var isVisible: Bool { window.isVisible }

    func show(_ result: VoiceResult) {
        self.result = result
        window.contentView = NSHostingView(rootView: VoiceCardView(result: result, settings: settings) { [weak self] in self?.hide() })
        let wasMoved = isVisible && placed.map { $0.origin != window.frame.origin } ?? false
        fit(keepsTopLeft: wasMoved)
        window.orderFrontRegardless()
    }

    func hide() {
        window.orderOut(nil)
        placed = nil
        result = nil
    }

    /// The text size or look changed.
    func refresh() {
        guard isVisible else { return }
        fit(keepsTopLeft: true)
    }

    /// The pill moved or changed size.
    func follow() {
        guard isVisible, let placed, placed == window.frame else { return }
        fit(keepsTopLeft: false)
    }

    /// Tall enough for the text, up to most of the screen. Past that it scrolls.
    private func fit(keepsTopLeft: Bool) {
        guard let result else { return }
        window.appearance = settings.voiceLook.appearance
        let pill = pill()
        let anchor = keepsTopLeft ? window.frame : pill ?? .zero
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        let width = min(max(settings.voiceCardWidth, 320), area.width - 40)
        let measure = NSHostingView(rootView: VoiceCardText(result: result, scale: settings.voiceTextScale).frame(width: width))
        let top = keepsTopLeft ? min(window.frame.maxY, area.maxY) : (pill?.minY ?? area.maxY - 62) - 10
        let height = min(max(measure.fittingSize.height + VoiceCardView.barHeight, 140), max(area.height * 0.75, 200))
        let left = keepsTopLeft ? window.frame.minX : (pill?.midX ?? area.midX) - width / 2
        // The whole card on screen, wherever the pill was dragged.
        let frame = NSRect(x: min(max(left, area.minX + 8), max(area.maxX - width - 8, area.minX + 8)),
                           y: max(top - height, area.minY + 8), width: width, height: height)
        isPlacing = true
        window.setFrame(frame, display: true)
        isPlacing = false
        if !keepsTopLeft { placed = window.frame }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard !isPlacing else { return }
        settings.voiceCardWidth = window.frame.width
    }
}

struct VoiceCardView: View {
    static let barHeight: CGFloat = 46
    let result: VoiceResult
    @ObservedObject var settings: AppSettings
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VoiceCardText(result: result, scale: settings.voiceTextScale)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(spacing: 4) {
                button("textformat.size.smaller", "Smaller text") { settings.stepVoiceText(-1) }
                    .disabled(settings.voiceTextScale <= AppSettings.voiceTextScales[0])
                button("textformat.size.larger", "Bigger text") { settings.stepVoiceText(1) }
                    .disabled(settings.voiceTextScale >= AppSettings.voiceTextScales.last ?? 1)
                button("doc.on.doc", "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(result.title + "\n\n" + result.text, forType: .string)
                }
                Spacer()
                button("xmark", "Close", action: close)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.barHeight - 1)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.separator))
        // The text can come from a web page, so only a link you clicked yourself opens, and only a web or mail link.
        .environment(\.openURL, OpenURLAction { url in
            guard !VoicePanelView.isFromConch, ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return .discarded }
            return .systemAction
        })
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button { if !VoicePanelView.isFromConch { action() } } label: {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(width: 36, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The title and the text, laid out from light Markdown: headings, lists, tables, code and paragraphs.
struct VoiceCardText: View {
    let result: VoiceResult
    let scale: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            Text(result.title)
                .font(.system(size: 21 * scale, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(VoiceBlock.parse(result.text).enumerated()), id: \.offset) { view(of: $0.element) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(of block: VoiceBlock) -> some View {
        switch block {
        case .heading(let text):
            inline(text).font(.system(size: 18 * scale, weight: .semibold)).padding(.top, 4 * scale).accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            inline(text).font(.system(size: 16 * scale)).lineSpacing(3 * scale)
        case .item(let marker, let text, let level):
            HStack(alignment: .firstTextBaseline, spacing: 8 * scale) {
                Text(marker).foregroundStyle(.secondary).monospacedDigit()
                inline(text).lineSpacing(3 * scale)
            }
            .font(.system(size: 16 * scale))
            .padding(.leading, CGFloat(level) * 18 * scale)
        case .code(let text):
            Text(text).font(.system(size: 14 * scale, design: .monospaced))
                .padding(10 * scale)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        case .table(let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 18 * scale, verticalSpacing: 7 * scale) {
                ForEach(Array(rows.enumerated()), id: \.offset) { number, row in
                    if number > 0 { Divider() }
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { inline($0.element).fontWeight(number == 0 ? .semibold : .regular) }
                    }
                }
            }
            .font(.system(size: 15 * scale))
            .padding(.vertical, 4 * scale)
        }
    }

    private func inline(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)).map { Text($0) } ?? Text(verbatim: text)
    }
}

enum VoiceBlock: Equatable {
    case heading(String)
    case paragraph(String)
    case item(marker: String, text: String, level: Int)
    case code(String)
    /// The first row is the header. Every row is as long as the first.
    case table([[String]])

    static func parse(_ text: String) -> [VoiceBlock] {
        var blocks: [VoiceBlock] = []
        var paragraph: [String] = []
        var rows: [[String]] = []
        var code: [String]?
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            if let width = rows.first?.count {
                blocks.append(.table(rows.map { Array(($0 + Array(repeating: "", count: width)).prefix(width)) }))
            }
            paragraph = []
            rows = []
        }
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                flush()
                if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) }
                code = code == nil ? [] : nil
            } else if code != nil {
                code?.append(raw)
            } else if line.isEmpty {
                flush()
            } else if line.hasPrefix("|"), line.count > 1 {
                if !paragraph.isEmpty { flush() }
                var inner = line.dropFirst()
                if inner.hasSuffix("|") { inner = inner.dropLast() }
                let cells = inner.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                // The line of dashes under a header.
                if !cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-:".contains($0) } }) { rows.append(cells) }
            } else if let match = line.firstMatch(of: #/^#{1,6}\s+(.+)$/#) {
                flush()
                blocks.append(.heading(String(match.1)))
            } else if let match = line.firstMatch(of: #/^([-*•]|\d{1,3}[.)])\s+(.+)$/#) {
                flush()
                let indent = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                let marker = match.1.first?.isNumber == true ? String(match.1) : "•"
                blocks.append(.item(marker: marker, text: String(match.2), level: min(indent / 2, 3)))
            } else {
                if !rows.isEmpty { flush() }
                paragraph.append(line)
            }
        }
        flush()
        if let lines = code, !lines.isEmpty { blocks.append(.code(lines.joined(separator: "\n"))) }
        return blocks
    }
}
