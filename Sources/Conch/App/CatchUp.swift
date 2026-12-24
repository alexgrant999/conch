import AppKit
import SwiftUI

// Owner: catch up (feature/ai-catch-up).

/// Catch Up: one sheet over the main window listing what needs you (waiting, then finished, in jump order) and what
/// is still running, each with a one-line summary of its screen from SessionSummaries. Clicking a row shows that
/// session. Shift+Cmd+J, the command palette and the menu bar item all come through here.
@MainActor
final class CatchUp: NSObject, NSMenuItemValidation {
    /// Menu items hold their target weakly.
    static let shared = CatchUp()
    static let nothingMessage = "All caught up"

    private var sheet: NSViewController?

    struct Row: Identifiable {
        enum State { case waiting(message: String?), finished, working }
        let session: TerminalSession
        let project: String
        let state: State
        var id: UUID { session.id }
    }

    /// Waiting and finished sessions in `SessionStore.waitingSessions` order, then busy ones the user is not looking
    /// at, in sidebar order.
    static func rows(store: SessionStore) -> [Row] {
        var projects: [UUID: String] = [:]
        for group in store.groups {
            let name = store.project(of: group).name
            for session in group.sessions { projects[session.id] = name }
        }
        let waiting = store.waitingSessions
        let working = store.allSessions.filter {
            $0.activity == .busy && !$0.isVisibleToUser && $0.attention.rank < Attention.done.rank
        }
        return waiting.map { session in
            if case .needsInput(let message) = session.attention {
                return Row(session: session, project: projects[session.id] ?? "", state: .waiting(message: message))
            }
            return Row(session: session, project: projects[session.id] ?? "", state: .finished)
        } + working.map { Row(session: $0, project: projects[$0.id] ?? "", state: .working) }
    }

    /// Shows the sheet, or says "All caught up" when nothing is waiting or running out of sight. Asks for summaries
    /// the sheet does not have yet. Running sessions are always summarised again, since they keep changing.
    static func show(store: SessionStore) {
        AppActions.showMainWindow()
        let rows = rows(store: store)
        guard !rows.isEmpty else {
            Toast.show(nothingMessage)
            return
        }
        let summaries = SessionSummaries.shared
        for row in rows {
            let moment: SessionSummaries.Moment
            switch row.state {
            case .waiting: moment = .waiting
            case .finished: moment = .finished
            case .working: moment = .working
            }
            guard moment == .working || (summaries.summary(for: row.id) == nil && !summaries.isPending(row.id)) else {
                continue
            }
            Task { await summaries.summarize(row.session, moment) }
        }
        shared.present(store: store)
    }

    @objc func catchUp(_ sender: Any?) {
        Self.show(store: .shared)
    }

    /// Disabled while an alert or sheet is up, like Jump to Next Waiting.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        NSApp.modalWindow == nil && AppActions.mainWindow?.attachedSheet == nil
    }

    /// True while the sheet is on screen. Read by the smoke test.
    var isShowing: Bool { sheet?.presentingViewController != nil }

    func dismiss() {
        guard let sheet else { return }
        sheet.presentingViewController?.dismiss(sheet)
        self.sheet = nil
    }

    private func present(store: SessionStore) {
        guard let window = AppActions.mainWindow, let host = window.contentViewController, window.attachedSheet == nil else {
            return
        }
        let view = CatchUpView(store: store, summaries: .shared, pick: { [weak self] session in
            self?.dismiss()
            AttentionJump.show(session, store: store)
        }, close: { [weak self] in self?.dismiss() })
        let controller = NSHostingController(rootView: view)
        sheet = controller
        host.presentAsSheet(controller)
    }
}

private struct CatchUpView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var summaries: SessionSummaries
    let pick: (TerminalSession) -> Void
    let close: () -> Void

    var body: some View {
        let rows = CatchUp.rows(store: store)
        VStack(alignment: .leading, spacing: 12) {
            Text("Catch Up").font(.headline)
            if rows.isEmpty {
                Text(CatchUp.nothingMessage).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { row in
                            Button { pick(row.session) } label: { RowView(row: row, summary: summaries.summary(for: row.id),
                                                                         pending: summaries.isPending(row.id)) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 420)
            }
            if !summaries.isAvailable {
                Text("Turn on Apple Intelligence in System Settings to see what each session did.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

private struct RowView: View {
    let row: CatchUp.Row
    let summary: String?
    let pending: Bool
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            icon.frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.session.displayName).fontWeight(.semibold).lineLimit(1)
                    Text(row.project).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(detail).foregroundStyle(summary == nil ? .secondary : .primary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Color.primary.opacity(0.08) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var detail: String {
        if let summary { return summary }
        if pending { return "Summarising…" }
        switch row.state {
        case .waiting(let message):
            let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? "Waiting for your input" : trimmed
        case .finished: return "Finished"
        case .working: return "Working"
        }
    }

    @ViewBuilder private var icon: some View {
        switch row.state {
        case .waiting: Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(.orange)
        case .finished: Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .green)
        case .working: Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
        }
    }
}
