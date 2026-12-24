import CoreAudio
import Foundation

/// Whatever is reading aloud on this Mac: its own reader (Speak Selection and Speak Screen), or the `say` command, which
/// is how a Claude session reads to you. Neither belongs to Conch, so stopping has to reach them separately.
enum MacReader {
    /// Matched by path, since macOS reports no bundle id for some processes.
    private static let programs = ["/AXVisualSupportAgent.app/Contents/MacOS/AXVisualSupportAgent", "/usr/bin/say"]

    static var isSpeaking: Bool { !readers().isEmpty }

    /// False when nothing was reading. launchd starts the Mac's own reader again when it is next needed.
    @discardableResult
    static func silence() -> Bool { end(readers()) }

    @discardableResult
    static func end(_ readers: [pid_t]) -> Bool { readers.map { kill($0, SIGTERM) == 0 }.contains(true) }

    static func readers() -> [pid_t] {
        playing().filter { pid in programs.contains { path(of: pid).hasSuffix($0) } }
    }

    /// Every process sending sound to an output right now.
    static func playing() -> [pid_t] {
        var address = property(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return [] }
        return processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).compactMap { process in
            guard read(process, kAudioProcessPropertyIsRunningOutput, UInt32(0)) == 1 else { return nil }
            return read(process, kAudioProcessPropertyPID, pid_t(0))
        }
    }

    private static func read<Value: FixedWidthInteger>(_ process: AudioObjectID, _ selector: AudioObjectPropertySelector, _ start: Value) -> Value? {
        var address = property(selector)
        var value = start
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func path(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
    }

    private static func property(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}
