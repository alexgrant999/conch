import AppKit

extension AppDelegate {
    /// No key equivalents: the shortcuts are global and would fire twice.
    func addVoiceMenuItems(to menu: NSMenu) {
        menu.addItem(.separator())
        for (title, action) in [("Voice Control", #selector(VoiceMenuTarget.toggleControl(_:))),
                                ("Dictate", #selector(VoiceMenuTarget.toggleDictation(_:))),
                                ("Ignore Sound Playing on This Mac", #selector(VoiceMenuTarget.toggleMacSound(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = VoiceMenuTarget.shared
            menu.addItem(item)
        }
    }
}

/// Menu items keep a weak target, so the shared instance keeps this one alive.
@MainActor
final class VoiceMenuTarget: NSObject, NSMenuItemValidation {
    static let shared = VoiceMenuTarget()

    @objc func toggleControl(_ sender: Any?) { VoiceControl.shared.toggle(.controlling) }
    @objc func toggleDictation(_ sender: Any?) { VoiceControl.shared.toggle(.dictating) }
    @objc func toggleMacSound(_ sender: Any?) { AppSettings.shared.voiceIgnoresMacSound.toggle() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleMacSound(_:)) {
            menuItem.state = AppSettings.shared.voiceIgnoresMacSound ? .on : .off
            return true
        }
        let isControl = menuItem.action == #selector(toggleControl(_:))
        menuItem.state = VoiceControl.shared.mode == (isControl ? .controlling : .dictating) ? .on : .off
        return true
    }
}
