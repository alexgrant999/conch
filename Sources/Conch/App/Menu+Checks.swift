import AppKit

// Owner: checks builder (feature/checks).

extension AppDelegate {
    /// Adds the Checks window to the menu passed in (the Window menu, after Modules).
    func addChecksMenuItems(to menu: NSMenu) {
        // An uppercase key implies Shift: ⇧⌘K.
        let checks = item("Checks", #selector(ChecksMenuTarget.showChecks(_:)), "K")
        checks.target = ChecksMenuTarget.shared
        menu.addItem(checks)
    }

    /// Wires check notifications and starts the library: it syncs the launchd jobs and watches for finished runs.
    func startChecks() {
        Notifier.shared.onActivateCheckRun = { slug, runID in
            ChecksWindowController.shared.present(selecting: slug, run: runID.isEmpty ? nil : runID)
        }
        CheckLibrary.shared.start()
        // A throwaway instance (CONCH_STATE_PATH) can open the window at launch, for screenshots while building.
        if ConchInfo.isIsolated, let slug = ProcessInfo.processInfo.environment["CONCH_SHOW_CHECKS"] {
            ChecksWindowController.shared.present(selecting: slug.isEmpty ? nil : slug)
        }
    }
}

/// Menu items hold their target weakly, so this lives for the whole run.
@MainActor
final class ChecksMenuTarget: NSObject, NSMenuItemValidation {
    static let shared = ChecksMenuTarget()

    @objc func showChecks(_ sender: Any?) {
        ChecksWindowController.shared.present()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        NSApp.modalWindow == nil
    }
}
