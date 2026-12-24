import AppKit
import Combine
import SwiftUI

/// The pill at the top of the screen while voice is on: what was understood, what is happening, and the button to stop
/// or answer. It floats over every app and never takes the keyboard. Results go in a card of their own (VoiceCard).
@MainActor
final class VoicePanel {
    let window: NSPanel
    private let host: NSHostingView<VoicePanelView>
    private var changes: AnyCancellable?
    /// The pill grew, shrank or appeared.
    var onMove: (() -> Void)?

    init(control: VoiceControl) {
        host = NSHostingView(rootView: VoicePanelView(control: control))
        window = Self.floatingPanel(NSRect(x: 0, y: 0, width: 200, height: 56), label: "Conch voice")
        window.contentView = host
        // Fits the text after every change, when the view has its new size.
        changes = control.objectWillChange.merge(with: AppSettings.shared.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.fit() } }
    }

    static func floatingPanel(_ frame: NSRect, label: String, resizable: Bool = false) -> NSPanel {
        let style: NSWindow.StyleMask = resizable ? [.borderless, .nonactivatingPanel, .resizable] : [.borderless, .nonactivatingPanel]
        let window = NSPanel(contentRect: frame, styleMask: style, backing: .buffered, defer: true)
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.setAccessibilityLabel(label)
        return window
    }

    func show() {
        guard !window.isVisible else { return fit() }
        let size = host.fittingSize
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        window.appearance = AppSettings.shared.voiceLook.appearance
        window.setFrame(NSRect(x: area.midX - size.width / 2, y: area.maxY - 10 - size.height, width: size.width, height: size.height), display: true)
        window.orderFrontRegardless()
        onMove?()
    }

    func hide() { window.orderOut(nil) }

    /// Keeps the top edge and the middle where they are, wherever the pill was dragged to.
    private func fit() {
        guard window.isVisible else { return }
        window.appearance = AppSettings.shared.voiceLook.appearance
        let size = host.fittingSize
        let old = window.frame
        guard abs(size.height - old.height) > 0.5 || abs(size.width - old.width) > 0.5 else { return }
        window.setFrame(NSRect(x: old.midX - size.width / 2, y: old.maxY - size.height, width: size.width, height: size.height), display: true)
        onMove?()
    }
}

/// How the pill and the card look, picked in Settings or by voice.
enum VoiceLook: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: "Match the Mac"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// What the pill says, worked out from the state of voice. Apart from the view so it can be checked.
struct VoicePillText: Equatable {
    var title: String
    var detail = ""

    static func from(question: String?, isWorking: Bool, isHearing: Bool, isProblem: Bool, isIdle: Bool, task: String?,
                     status: String, transcript: String) -> VoicePillText {
        if let question { return .init(title: question, detail: "Or say yes or no") }
        if isHearing, !transcript.isEmpty { return .init(title: transcript) }
        if isProblem { return .init(title: status) }
        if isWorking {
            // Until Claude has said what it understood, your own words stand in.
            let title = task ?? (transcript.isEmpty ? status : transcript)
            return .init(title: title, detail: title == status ? "" : status)
        }
        // After a request that had a name the answer speaks for itself. Otherwise show the words, in case they are wrong.
        return .init(title: status, detail: isIdle || task != nil ? "" : transcript)
    }
}

/// As wide as its text up to a limit, then wraps.
struct CappedWidth: Layout {
    var limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let natural = view.sizeThatFits(.unspecified)
        guard natural.width > limit else { return natural }
        return view.sizeThatFits(ProposedViewSize(width: limit, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct VoicePanelView: View {
    @ObservedObject var control: VoiceControl
    @ObservedObject private var settings = AppSettings.shared

    private var scale: CGFloat { settings.voiceTextScale }
    /// The icon and buttons grow with the text, but not as far.
    private var iconScale: CGFloat { min(max(scale, 1), 1.5) }

    var body: some View {
        let text = control.pillText
        HStack(spacing: 10) {
            indicator
            CappedWidth(limit: 460 * min(scale, 1.5)) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(text.title)
                        .font(.system(size: 17 * scale, weight: .semibold))
                        .lineLimit(5)
                        .truncationMode(control.isHearing ? .head : .tail)
                    if !text.detail.isEmpty {
                        Text(text.detail)
                            .font(.system(size: 14 * scale))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.head)
                    }
                }
            }
            buttons
        }
        .padding(.leading, 11)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .frame(minHeight: 52)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26))
        .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(.separator))
    }

    @ViewBuilder private var buttons: some View {
        if control.question != nil {
            HStack(spacing: 6) {
                answer("Yes", true)
                answer("No", false)
            }
        } else {
            HStack(spacing: 2) {
                if control.mode != .off { macSoundButton }
                if control.isWorking {
                    round("stop.fill", "Stop this task", help: "Stop this task (Esc)", isStrong: true) { control.stopTask() }
                } else {
                    round("xmark", "Turn voice off", help: "Turn voice off (Esc twice)", isStrong: false) { control.end() }
                }
            }
        }
    }

    /// Drawn by hand: the system draws its own buttons as inactive in a panel that never has the keyboard.
    private func answer(_ title: String, _ yes: Bool) -> some View {
        Button { byHand { control.settle(yes) } } label: {
            Text(title)
                .font(.system(size: 15 * iconScale, weight: .semibold))
                .foregroundStyle(yes ? Color.white : .primary)
                .padding(.horizontal, 16 * iconScale)
                .frame(height: 36 * iconScale)
                .background(Capsule().fill(yes ? AnyShapeStyle(Color(red: 0.04, green: 0.4, blue: 0.82)) : AnyShapeStyle(.quaternary)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var macSoundButton: some View {
        Button { byHand { settings.voiceIgnoresMacSound.toggle() } } label: {
            Image(systemName: control.ignoresMacSound ? "speaker.slash" : "speaker.wave.2.fill")
                .font(.system(size: 13 * iconScale, weight: .semibold))
                .frame(width: 32 * iconScale, height: 38 * iconScale)
                .contentShape(Rectangle())
                .foregroundStyle(control.ignoresMacSound ? Color.secondary : .accentColor)
        }
        .buttonStyle(.plain)
        .help(control.ignoresMacSound ? "Ignoring sound from this Mac. Click to listen to it too." : "Listening to sound from this Mac too. Click to ignore it.")
        .accessibilityLabel(control.ignoresMacSound ? "Listen to sound from this Mac" : "Ignore sound from this Mac")
    }

    private func round(_ symbol: String, _ label: String, help: String, isStrong: Bool, action: @escaping () -> Void) -> some View {
        Button { byHand(action) } label: {
            Image(systemName: symbol)
                .font(.system(size: 12 * iconScale, weight: .bold))
                .foregroundStyle(isStrong ? Color(nsColor: .windowBackgroundColor) : .primary)
                .frame(width: 28 * iconScale, height: 28 * iconScale)
                .background(Circle().fill(isStrong ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary)))
                .frame(width: 38 * iconScale, height: 38 * iconScale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var indicator: some View {
        let tint = control.isProblem ? Color.orange : SessionGlyph.claudeOrange
        Image(systemName: symbol)
            .font(.system(size: 14 * iconScale, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: 32 * iconScale, height: 32 * iconScale)
            .background(Circle().fill(tint.opacity(0.2)).scaleEffect(1 + CGFloat(min(control.level * 5, 0.4))))
            .animation(.easeOut(duration: 0.12), value: control.level)
            .overlay { if control.isWorking, control.question == nil { VoiceSpinner(tint: tint) } }
            .accessibilityLabel(control.isWorking ? "Working" : control.mode == .dictating ? "Dictating" : control.mode == .off ? "Voice is off" : "Listening")
    }

    private var symbol: String {
        if control.question != nil { return "questionmark" }
        if control.isProblem { return "exclamationmark" }
        return control.mode == .dictating ? "character.cursor.ibeam" : "chevron.right"
    }

    private func byHand(_ action: () -> Void) {
        if !VoicePanelView.isFromConch { action() }
    }

    /// A click Conch made itself. Claude must not be able to answer its own question.
    static var isFromConch: Bool {
        NSApp.currentEvent?.cgEvent?.getIntegerValueField(.eventSourceUserData) == MacInput.tag
    }
}

private struct VoiceSpinner: View {
    var tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTurning = false

    var body: some View {
        Circle().trim(from: 0, to: 0.28)
            .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(isTurning ? 360 : 0))
            .animation(reduceMotion ? nil : .linear(duration: 1).repeatForever(autoreverses: false), value: isTurning)
            .onAppear { isTurning = true }
    }
}
