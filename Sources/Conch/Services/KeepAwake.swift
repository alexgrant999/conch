import Combine
import Foundation
import IOKit.pwr_mgt

/// Holds off idle sleep while an assistant session is working and for `linger` after the last one stops, so a
/// session can still be picked up from the Claude app on a phone. The display may sleep, and closing the lid or
/// choosing Sleep still sleeps the Mac. Follows `AppSettings.keepAwakeWhileWorking`.
@MainActor
final class KeepAwake {
    static let shared = KeepAwake()
    static let linger: TimeInterval = 3600

    var now: () -> Date = { Date() }
    private(set) var isHolding = false

    private var settings: AppSettings?
    private var busy: Set<UUID> = []
    private var lastWork: Date?
    private var observers: [UUID: AnyCancellable] = [:]
    private var settingObserver: AnyCancellable?
    private var assertion = IOPMAssertionID(kIOPMNullAssertionID)
    private var release: Timer?

    /// Nothing is held before this, so the smoke test never keeps the Mac awake.
    func start(settings: AppSettings) {
        self.settings = settings
        settingObserver = settings.$keepAwakeWhileWorking
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
        update()
    }

    /// Called by the store for every session it wires. Shells do not count (a dev server prints all day) and cloud
    /// sessions do not run on this Mac.
    func watch(_ session: TerminalSession) {
        guard session.spec.kind != .shell, session.spec.kind != .cloud else { return }
        let id = session.id
        observers[id] = session.$activity
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.note(id, busy: false)
                self?.observers.removeValue(forKey: id)
            } receiveValue: { [weak self] activity in
                self?.note(id, busy: activity == .busy)
            }
    }

    func note(_ id: UUID, busy isBusy: Bool) {
        if isBusy { busy.insert(id) } else if busy.remove(id) == nil { return }
        lastWork = now()
        update()
    }

    func update() {
        release?.invalidate()
        release = nil
        var until: Date?
        if settings?.keepAwakeWhileWorking == true {
            if !busy.isEmpty {
                until = .distantFuture
            } else if let lastWork, now() < lastWork.addingTimeInterval(Self.linger) {
                until = lastWork.addingTimeInterval(Self.linger)
            }
        }
        setHolding(until != nil)
        guard let until, until != .distantFuture else { return }
        let timer = Timer(timeInterval: until.timeIntervalSince(now()) + 1, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
        RunLoop.main.add(timer, forMode: .common)
        release = timer
    }

    private func setHolding(_ hold: Bool) {
        guard hold != isHolding else { return }
        if hold {
            let reason = "\(ConchInfo.appName): a session is working or was within the last hour" as CFString
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn), reason, &assertion)
            isHolding = result == kIOReturnSuccess
        } else {
            IOPMAssertionRelease(assertion)
            assertion = IOPMAssertionID(kIOPMNullAssertionID)
            isHolding = false
        }
    }
}
