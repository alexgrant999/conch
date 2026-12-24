import AppKit
import Carbon.HIToolbox

/// Moves the mouse and types. Every event carries `tag`, so `UserInputWatch` can tell Conch's own from yours.
@MainActor
enum MacInput {
    nonisolated static let tag: Int64 = 0x434F_4E43_48

    private static let source: CGEventSource? = {
        let source = CGEventSource(stateID: .privateState)
        source?.userData = tag
        // Conch's typing must not hold back yours.
        source?.localEventsSuppressionInterval = 0
        return source
    }()

    static var isAllowed: Bool { AXIsProcessTrusted() }

    /// Shows the system's own prompt, which links to the right settings pane.
    static func askForAccess() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    /// Global coordinates from the top left of the main display, as Quartz and Accessibility use.
    static var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    // MARK: - Mouse

    /// Glides there, so you can see where it is going and stop it.
    static func move(to target: CGPoint) async {
        let start = pointer
        let distance = hypot(target.x - start.x, target.y - start.y)
        let steps = max(1, min(18, Int(distance / 25)))
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let eased = t * t * (3 - 2 * t)
            post(.mouseMoved, at: CGPoint(x: start.x + (target.x - start.x) * eased, y: start.y + (target.y - start.y) * eased))
            await pause(0.008)
        }
    }

    static func click(_ kind: MouseClick = .single, flags: CGEventFlags = []) async {
        let point = pointer
        let (down, up, button): (CGEventType, CGEventType, CGMouseButton) = kind == .right
            ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        for count in 1...(kind == .double ? 2 : 1) {
            post(down, at: point, button: button, count: count, flags: flags)
            await pause(0.03)
            post(up, at: point, button: button, count: count, flags: flags)
            await pause(0.03)
        }
    }

    static func drag(from start: CGPoint, to end: CGPoint) async {
        await move(to: start)
        post(.leftMouseDown, at: start, count: 1)
        await pause(0.1)
        for step in 1...20 {
            let t = Double(step) / 20
            post(.leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t), count: 1)
            await pause(0.012)
        }
        await pause(0.1)
        post(.leftMouseUp, at: end, count: 1)
    }

    static func scroll(_ direction: ScrollDirection, lines: Int) async {
        // In small steps, which apps draw as a smooth scroll.
        var left = lines
        while left > 0 {
            let step = Int32(min(left, 3))
            left -= 3
            let (dy, dx): (Int32, Int32) = switch direction {
            case .up: (step, 0)
            case .down: (-step, 0)
            case .left: (0, step)
            case .right: (0, -step)
            }
            let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)
            event?.setIntegerValueField(.eventSourceUserData, value: tag)
            event?.post(tap: .cghidEventTap)
            await pause(0.012)
        }
    }

    private static func post(_ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left, count: Int = 0,
                             flags: CGEventFlags = []) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        event.flags = flags
        if count > 0 { event.setIntegerValueField(.mouseEventClickState, value: Int64(count)) }
        event.setIntegerValueField(.eventSourceUserData, value: tag)
        event.post(tap: .cghidEventTap)
    }

    // MARK: - Keyboard

    /// Types text as it is, whatever the keyboard layout. Return and Tab go as real keys.
    static func type(_ text: String) async {
        var chunk: [UniChar] = []
        func flush() async {
            guard !chunk.isEmpty else { return }
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                send(event)
            }
            chunk.removeAll()
            await pause(0.006)
        }
        for character in text {
            if character.isNewline || character == "\t" {
                await flush()
                await press(code: CGKeyCode(character == "\t" ? kVK_Tab : kVK_Return), flags: [])
                continue
            }
            let units = Array(String(character).utf16)
            if chunk.count + units.count > 16 { await flush() }
            chunk += units
        }
        await flush()
    }

    static func backspace(_ count: Int) async {
        for _ in 0..<count { await press(code: CGKeyCode(kVK_Delete), flags: []) }
    }

    /// False when the current keyboard layout has no such key.
    @discardableResult
    static func press(_ combo: KeyCombo) async -> Bool {
        var flags: CGEventFlags = []
        for modifier in combo.modifiers {
            switch modifier {
            case .cmd: flags.insert(.maskCommand)
            case .ctrl: flags.insert(.maskControl)
            case .opt: flags.insert(.maskAlternate)
            case .shift: flags.insert(.maskShift)
            case .fn: flags.insert(.maskSecondaryFn)
            }
        }
        if let code = KeyCombo.codes[combo.key] ?? layoutCode(for: combo.key) {
            await press(code: CGKeyCode(code), flags: flags)
            return true
        }
        guard flags.isEmpty else { return false }
        await type(combo.key)
        return true
    }

    private static func press(code: CGKeyCode, flags: CGEventFlags) async {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            send(event)
            await pause(0.004)
        }
    }

    private static func send(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: tag)
        event?.post(tap: .cghidEventTap)
    }

    /// The key that types this character on the current layout, so cmd+a is right on AZERTY too.
    private static func layoutCode(for key: String) -> UInt16? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes -> UInt16? in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            for code in UInt16(0)..<UInt16(128) {
                var dead: UInt32 = 0
                var length = 0
                var out = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, out.count, &length, &out)
                if status == noErr, length > 0, String(utf16CodeUnits: out, count: length) == key { return code }
            }
            return nil
        }
    }

    static func pause(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// Sees the real mouse and keyboard while voice is on, so touching them takes back control. Listens only: nothing is
/// blocked, stored or passed on.
@MainActor
final class UserInputWatch {
    enum Event { case movedMouse, clicked, typed, escape }

    var onEvent: ((Event) -> Void)?
    private var tap: CFMachPort?
    private var loopSource: CFRunLoopSource?
    private var travelled: Double = 0
    private var travelStarted = Date.distantPast

    /// Points the mouse has to travel within `window` to count. Less is a nudged desk.
    private static let travel: Double = 60
    private static let window: TimeInterval = 0.5

    /// False when macOS will not allow it.
    func start() -> Bool {
        guard tap == nil else { return true }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .keyDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, info in
            if let info {
                let watch = Unmanaged<UserInputWatch>.fromOpaque(info).takeUnretainedValue()
                MainActor.assumeIsolated { watch.handle(type, event) }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        loopSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), loopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let loopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), loopSource, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        loopSource = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        // macOS switches a tap off when the app was slow once.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard event.getIntegerValueField(.eventSourceUserData) != MacInput.tag else { return }
        switch type {
        case .mouseMoved, .leftMouseDragged:
            if Date().timeIntervalSince(travelStarted) > Self.window {
                travelStarted = Date()
                travelled = 0
            }
            travelled += hypot(event.getDoubleValueField(.mouseEventDeltaX), event.getDoubleValueField(.mouseEventDeltaY))
            if travelled > Self.travel {
                travelled = 0
                onEvent?(.movedMouse)
            }
        case .leftMouseDown, .rightMouseDown:
            onEvent?(.clicked)
        case .keyDown:
            onEvent?(event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Escape) ? .escape : .typed)
        default:
            break
        }
    }
}

/// Shortcuts that work in every app. Carbon's, because they need no permission.
@MainActor
final class GlobalHotKeys {
    static let shared = GlobalHotKeys()

    /// Longer than this is holding the shortcut, not tapping it.
    nonisolated static let holdThreshold: TimeInterval = 0.5

    /// Whether a press was still down at the threshold.
    private final class Press: @unchecked Sendable {
        private let lock = NSLock()
        private var held = false
        var wasHeld: Bool {
            get { lock.withLock { held } }
            set { lock.withLock { held = newValue } }
        }
    }

    /// Replaced in the smoke checks, which press no keys.
    var isKeyDown: @Sendable (CGKeyCode) -> Bool = { CGEventSource.keyState(.hidSystemState, key: $0) }
    private var handlers: [UInt32: (keyCode: CGKeyCode, call: (_ isDown: Bool, _ wasHeld: Bool) -> Void)] = [:]
    private var presses: [UInt32: Press] = [:]
    private var references: [EventHotKeyRef] = []
    private var isInstalled = false

    /// `wasHeld` comes with the release: the key was held down, not tapped. False when another app already has the shortcut.
    @discardableResult
    func register(keyCode: Int, modifiers: Int, handler: @escaping (_ isDown: Bool, _ wasHeld: Bool) -> Void) -> Bool {
        installHandler()
        let id = UInt32(handlers.count + 1)
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), EventHotKeyID(signature: 0x434F_4E43, id: id),
                                         GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return false }
        references.append(reference)
        handlers[id] = (CGKeyCode(keyCode), handler)
        return true
    }

    private func installHandler() {
        guard !isInstalled else { return }
        isInstalled = true
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let isDown = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            MainActor.assumeIsolated { GlobalHotKeys.shared.handle(id.id, isDown: isDown) }
            return noErr
        }, types.count, &types, nil, nil)
    }

    /// Starting the microphone can keep the main thread busy for over a second, and a release that comes meanwhile
    /// arrives late with a late time on it. So another thread looks at the key itself.
    private func handle(_ id: UInt32, isDown: Bool) {
        guard let handler = handlers[id] else { return }
        guard isDown else { return handler.call(false, presses.removeValue(forKey: id)?.wasHeld ?? false) }
        let press = Press()
        presses[id] = press
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + Self.holdThreshold) { [isKeyDown] in
            press.wasHeld = isKeyDown(handler.keyCode)
        }
        handler.call(true, false)
    }
}
