import AppKit
import SwiftUI

// Owner: checks builder (feature/checks).

/// Which check, and which of its runs, the Checks window shows.
@MainActor
final class ChecksWindowModel: ObservableObject {
    @Published var selectedID: String?
    @Published var selectedRunID: String?
    /// Unsaved edits by check id. Kept while the app runs, so switching checks never loses them.
    @Published var drafts: [String: CheckDraft] = [:]
}

/// The Checks window (Window menu, ⇧⌘K): checks on the left, the selected one's settings, prompt and runs on the right.
@MainActor
final class ChecksWindowController: NSWindowController, NSWindowDelegate {
    static let shared = ChecksWindowController()

    let model = ChecksWindowModel()

    private init() {
        let hosting = NSHostingController(rootView: ChecksView(library: .shared, model: model))
        hosting.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.title = "Checks"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: 900, height: 680))
        window.contentMinSize = NSSize(width: 700, height: 460)
        window.center()
        if !ConchInfo.isIsolated {
            window.setFrameUsingName("ConchChecksWindow")
            window.setFrameAutosaveName("ConchChecksWindow")
        }
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Shows the window, on `checkID` (and `runID`) when given.
    func present(selecting checkID: String? = nil, run runID: String? = nil) {
        if let checkID { model.selectedID = checkID }
        if let runID { model.selectedRunID = runID }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        AppActions.activateApp()
        CheckLibrary.shared.isWindowVisible = true
        CheckLibrary.shared.reload()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        CheckLibrary.shared.isWindowVisible = true
        CheckLibrary.shared.reload()
    }

    func windowWillClose(_ notification: Notification) {
        CheckLibrary.shared.isWindowVisible = false
    }
}
