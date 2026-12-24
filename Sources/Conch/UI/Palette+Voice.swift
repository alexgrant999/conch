import SwiftUI

extension PaletteModel {
    func voiceCommands() -> [PaletteItem] {
        let ignores = AppSettings.shared.voiceIgnoresMacSound
        return [
            PaletteItem(id: "cmd:Voice Control", symbol: "waveform", title: "Voice Control",
                        detail: "Say what to do and Claude does it on this Mac",
                        hint: VoiceControl.Mode.controlling.shortcut, primary: { VoiceControl.shared.toggle(.controlling) }),
            PaletteItem(id: "cmd:Dictate", symbol: "character.cursor.ibeam", title: "Dictate",
                        detail: "Type what you say where the cursor is",
                        hint: VoiceControl.Mode.dictating.shortcut, primary: { VoiceControl.shared.toggle(.dictating) }),
            PaletteItem(id: "cmd:Voice Mac Sound", symbol: ignores ? "speaker.wave.2" : "speaker.slash",
                        title: ignores ? "Voice: Listen to This Mac's Sound" : "Voice: Ignore This Mac's Sound",
                        detail: ignores ? "Also hear what is playing on screen" : "Hear only you",
                        primary: { AppSettings.shared.voiceIgnoresMacSound.toggle() }),
        ]
    }
}
