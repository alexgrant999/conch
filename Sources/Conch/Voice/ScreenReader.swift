import AppKit
import ApplicationServices
import ScreenCaptureKit

/// Something on screen Claude or a spoken command can point at.
struct ScreenElement {
    var id: Int
    var kind: String
    var label: String
    var value: String
    var frame: CGRect
    var isFocused: Bool
    var isEnabled: Bool
    var element: AXUIElement
}

/// The front window as Accessibility describes it. Far quicker than a picture, and precise about where things are.
struct ScreenSnapshot {
    var app = ""
    var bundleID = ""
    var window = ""
    var elements: [ScreenElement] = []
    var isTruncated = false

    func element(_ id: Int) -> ScreenElement? { elements.first { $0.id == id } }

    /// The one element a spoken label means. nil when none or several could be.
    func match(_ spoken: String) -> ScreenElement? {
        let wanted = VoiceGrammar.normalize(spoken)
        let candidates = elements.filter { $0.kind != "text" && $0.isEnabled && !$0.label.isEmpty }
        let exact = candidates.filter { VoiceGrammar.normalize($0.label) == wanted }
        if !exact.isEmpty { return Self.single(exact) }
        return Self.single(candidates.filter { (" " + VoiceGrammar.normalize($0.label) + " ").contains(" " + wanted + " ") })
    }

    /// A link and the text inside it sit on the same spot and count as one.
    private static func single(_ found: [ScreenElement]) -> ScreenElement? {
        guard let first = found.first else { return nil }
        return found.allSatisfy { $0.frame.contains(first.center) || first.frame.contains($0.center) } ? first : nil
    }

    var description: String {
        var lines = ["Front app: \(app)" + (window.isEmpty ? "" : ", window “\(window)”")]
        for item in elements {
            if item.kind == "text" { lines.append("- \(item.label)"); continue }
            var line = "[\(item.id)] \(item.kind)"
            if !item.label.isEmpty { line += " “\(item.label)”" }
            if !item.value.isEmpty { line += " = “\(item.value)”" }
            if item.isFocused { line += " (focused)" }
            if !item.isEnabled { line += " (disabled)" }
            lines.append(line)
        }
        if elements.isEmpty { lines.append("This window does not describe its contents. Use look with picture true.") }
        if isTruncated { lines.append("(more not listed)") }
        return lines.joined(separator: "\n")
    }
}

extension ScreenElement {
    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
}

enum ScreenReader {
    private static let queue = DispatchQueue(label: "com.alexgrant.conch.screen-reader", qos: .userInitiated)
    private static let maxElements = 220
    private static let maxNodes = 2500
    private static let deadline: TimeInterval = 0.8

    /// Off the main thread: a hung app answers slowly, and Conch's own window answers from the main thread.
    static func snapshot() async -> ScreenSnapshot {
        guard let front = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication }) else { return ScreenSnapshot() }
        let (pid, name, bundle) = (front.processIdentifier, front.localizedName ?? "", front.bundleIdentifier ?? "")
        return await withCheckedContinuation { done in
            queue.async { done.resume(returning: read(pid: pid, app: name, bundleID: bundle)) }
        }
    }

    private static func read(pid: pid_t, app: String, bundleID: String) -> ScreenSnapshot {
        var snapshot = ScreenSnapshot(app: app, bundleID: bundleID)
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.4)
        // Electron apps only describe themselves once something asks.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard let window = element(root, kAXFocusedWindowAttribute) ?? element(root, kAXMainWindowAttribute) else { return snapshot }
        snapshot.window = clip(string(window, kAXTitleAttribute), 100)
        let bounds = frame(window)
        let end = Date().addingTimeInterval(deadline)
        var stack = [window]
        var visited = 0
        while let node = stack.popLast() {
            visited += 1
            guard visited <= maxNodes, snapshot.elements.count < maxElements, Date() < end else {
                snapshot.isTruncated = true
                break
            }
            let details = Details(node)
            if let rect = details.frame, bounds.width > 0, rect.width > 0, !rect.intersects(bounds) { continue }
            let item = details.item(id: snapshot.elements.count + 1, element: node)
            if let item { snapshot.elements.append(item) }
            // A button's children only repeat its label.
            if let item, ["button", "link", "checkbox", "radio", "popup", "menu item", "tab"].contains(item.kind), !item.label.isEmpty { continue }
            stack.append(contentsOf: details.children.reversed())
        }
        return snapshot
    }

    /// What is under a point, for the check before a click.
    static func target(at point: CGPoint) async -> VoiceRisk.Target {
        await onQueue {
            var found: AXUIElement?
            AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &found)
            return found.map { target(of: $0) } ?? VoiceRisk.Target(app: "", bundleID: "")
        }
    }

    /// What has the keyboard, for the check before typing.
    static func focusedTarget() async -> VoiceRisk.Target {
        let front = await MainActor.run { NSWorkspace.shared.frontmostApplication.map { ($0.processIdentifier, $0.localizedName ?? "", $0.bundleIdentifier ?? "") } }
        return await onQueue {
            guard let front else { return VoiceRisk.Target(app: "", bundleID: "") }
            let app = AXUIElementCreateApplication(front.0)
            AXUIElementSetMessagingTimeout(app, 0.4)
            guard let focused = element(app, kAXFocusedUIElementAttribute) else {
                return VoiceRisk.Target(app: front.1, bundleID: front.2)
            }
            return target(of: focused)
        }
    }

    private static func onQueue<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { done in queue.async { done.resume(returning: work()) } }
    }

    private static func target(of start: AXUIElement) -> VoiceRisk.Target {
        var pid: pid_t = 0
        AXUIElementGetPid(start, &pid)
        let app = NSRunningApplication(processIdentifier: pid)
        var target = VoiceRisk.Target(app: app?.localizedName ?? "", bundleID: app?.bundleIdentifier ?? "")
        var node: AXUIElement? = start
        // The label is often on the button around the image or text that was hit.
        for depth in 0..<5 {
            guard let current = node else { break }
            let details = Details(current)
            if details.subrole == kAXSecureTextFieldSubrole { target.isPassword = true }
            if target.label.isEmpty, depth == 0 || details.kind != nil { target.label = clip(details.label, 200) }
            if details.kind != nil, details.kind != "text", !target.label.isEmpty { break }
            node = element(current, kAXParentAttribute)
        }
        if pid == getpid(), let window = element(start, kAXWindowAttribute), string(window, kAXTitleAttribute) == "Settings" {
            target.isConchSettings = true
        }
        return target
    }

    // MARK: - Reading attributes

    /// The attributes of one element, fetched in a single call to the app.
    private struct Details {
        var role = "", subrole = "", label = "", value = ""
        var frame: CGRect?
        var isFocused = false, isEnabled = true
        var children: [AXUIElement] = []

        private static let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                    kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXFocusedAttribute,
                                    kAXEnabledAttribute, kAXChildrenAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute]

        init(_ element: AXUIElement) {
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, Self.names as CFArray, [], &raw) == .success,
                  let values = raw as? [AnyObject], values.count == Self.names.count else { return }
            role = values[0] as? String ?? ""
            subrole = values[1] as? String ?? ""
            isFocused = values[7] as? Bool ?? false
            isEnabled = values[8] as? Bool ?? true
            children = values[9] as? [AXUIElement] ?? []
            frame = ScreenReader.rect(values[5], values[6])
            let texts = [values[2], values[3], values[10], values[11]].compactMap { $0 as? String }
            label = texts.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
            if subrole == kAXSecureTextFieldSubrole {
                value = ""
            } else if let text = values[4] as? String {
                value = text
            } else if let number = values[4] as? NSNumber, CFGetTypeID(number) != AXValueGetTypeID() {
                value = number.stringValue
            }
            if role == kAXStaticTextRole, label.isEmpty { label = value }
        }

        var kind: String? {
            switch role {
            case kAXButtonRole: return subrole == kAXSwitchSubrole ? "switch" : "button"
            case "AXLink": return "link"
            case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole:
                return subrole == kAXSecureTextFieldSubrole ? "password field" : "field"
            case kAXCheckBoxRole: return "checkbox"
            case kAXRadioButtonRole: return subrole == "AXTabButton" ? "tab" : "radio"
            case kAXPopUpButtonRole, kAXMenuButtonRole: return "popup"
            case kAXMenuItemRole: return "menu item"
            case kAXSliderRole: return "slider"
            case kAXDisclosureTriangleRole: return "disclosure"
            case kAXRowRole: return label.isEmpty ? nil : "row"
            case kAXImageRole: return label.isEmpty ? nil : "image"
            case kAXStaticTextRole, "AXHeading": return "text"
            default: return nil
            }
        }

        func item(id: Int, element: AXUIElement) -> ScreenElement? {
            guard let kind, let frame, frame.width > 1, frame.height > 1 else { return nil }
            let label = ScreenReader.clip(label, 160)
            if kind == "text", label.isEmpty { return nil }
            // The end of a long text, which in a terminal is the part that matters.
            let shown = kind == "field" ? ScreenReader.clip(String(value.suffix(400)), 400) : ScreenReader.clip(value, 60)
            let states = ["checkbox", "radio", "switch", "tab"].contains(kind)
            return ScreenElement(id: id, kind: kind, label: label,
                                 value: kind == "text" ? "" : states ? (value == "1" ? "on" : "off") : shown,
                                 frame: frame, isFocused: isFocused, isEnabled: isEnabled, element: element)
        }
    }

    /// Where an element is now. It may have moved since the snapshot.
    static func currentFrame(of item: ScreenElement) async -> CGRect? {
        let rect = await onQueue { frame(item.element) }
        return rect.width > 0 ? rect : nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ parent: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(parent, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String { attribute(element, name) as? String ?? "" }

    private static func frame(_ element: AXUIElement) -> CGRect {
        rect(attribute(element, kAXPositionAttribute), attribute(element, kAXSizeAttribute)) ?? .zero
    }

    private static func rect(_ position: AnyObject?, _ size: AnyObject?) -> CGRect? {
        guard let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }

    // MARK: - Menus

    /// Picks a menu bar item by its path. Returns what went wrong, nil when it worked.
    static func pickMenu(_ path: [String]) async -> String? {
        guard let pid = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier }) else { return "No front app." }
        return await onQueue {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 1)
            guard var node = element(app, kAXMenuBarAttribute) else { return "This app has no menu bar." }
            for (index, title) in path.enumerated() {
                let wanted = VoiceGrammar.normalize(title)
                let items = menuItems(node)
                guard let next = items.first(where: { VoiceGrammar.normalize(string($0, kAXTitleAttribute)) == wanted }) else {
                    let names = items.map { string($0, kAXTitleAttribute) }.filter { !$0.isEmpty }
                    return "No “\(title)” there. The choices are: \(names.joined(separator: ", "))"
                }
                if index == path.count - 1 {
                    if attribute(next, kAXEnabledAttribute) as? Bool == false { return "“\(title)” is greyed out." }
                    return AXUIElementPerformAction(next, kAXPressAction as CFString) == .success ? nil : "The menu item did not respond."
                }
                node = next
            }
            return "Give a menu and an item."
        }
    }

    /// Items sit in an AXMenu inside the item that opens it.
    private static func menuItems(_ parent: AXUIElement) -> [AXUIElement] {
        let children = attribute(parent, kAXChildrenAttribute) as? [AXUIElement] ?? []
        if let menu = children.first, string(menu, kAXRoleAttribute) == kAXMenuRole {
            return attribute(menu, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        return children
    }

    // MARK: - Picture

    /// A picture of one display and how its pixels map to the screen.
    struct Picture {
        var jpeg: Data
        var size: CGSize
        var origin: CGPoint
        var scale: Double

        func point(x: Double, y: Double) -> CGPoint { CGPoint(x: origin.x + x * scale, y: origin.y + y * scale) }
    }

    private static let longestSide: Double = 1400

    /// The display the pointer is on, without Conch's own voice windows.
    static func picture(hiding panels: [CGWindowID]) async -> Picture? {
        guard CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        let pointer = await MacInput.pointer
        guard let display = content.displays.first(where: { $0.frame.contains(pointer) }) ?? content.displays.first else { return nil }
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { panels.contains($0.windowID) })
        let scale = max(1, max(display.frame.width, display.frame.height) / longestSide)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(display.frame.width / scale)
        configuration.height = Int(display.frame.height / scale)
        configuration.showsCursor = true
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
              let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else { return nil }
        return Picture(jpeg: jpeg, size: CGSize(width: image.width, height: image.height), origin: display.frame.origin, scale: scale)
    }
}
