import Foundation

extension SmokeTest {
    /// Smoke check 29. Its own KeepAwake with a moved clock: held while a session is busy and for the hour after,
    /// let go after that and when the setting is off.
    func checkKeepAwake() {
        var failures: [String] = []
        let settings = store.settings
        let original = settings.keepAwakeWhileWorking
        settings.keepAwakeWhileWorking = true
        var offset: TimeInterval = 0
        let keepAwake = KeepAwake()
        keepAwake.now = { Date().addingTimeInterval(offset) }
        keepAwake.start(settings: settings)
        let id = UUID()

        if keepAwake.isHolding { failures.append("held with nothing working") }
        keepAwake.note(id, busy: true)
        if !keepAwake.isHolding { failures.append("not held while busy") }
        keepAwake.note(id, busy: false)
        offset = KeepAwake.linger - 60
        keepAwake.update()
        if !keepAwake.isHolding { failures.append("let go inside the hour") }
        settings.keepAwakeWhileWorking = false
        keepAwake.update()
        if keepAwake.isHolding { failures.append("held with the setting off") }
        settings.keepAwakeWhileWorking = true
        keepAwake.update()
        if !keepAwake.isHolding { failures.append("not held again with the setting back on") }
        offset = KeepAwake.linger + 60
        keepAwake.update()
        if keepAwake.isHolding { failures.append("still held after the hour") }

        settings.keepAwakeWhileWorking = original
        record("29 keep awake", failures.isEmpty,
               failures.isEmpty ? "held while busy and for the hour after, then let go" : failures.joined(separator: "; "))
    }
}
