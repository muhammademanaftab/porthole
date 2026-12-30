import ApplicationServices
import Foundation
import PortholeCore

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

enum AXWindows {
    static func app(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return app
    }

    static func windowID(_ element: AXUIElement) -> UInt32? {
        var wid: CGWindowID = 0
        return _AXUIElementGetWindow(element, &wid) == .success ? wid : nil
    }

    static func window(id: UInt32, pid: pid_t) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app(pid), kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        return windows.first { windowID($0) == id }
    }

    static let attachedRoles: Set<String> = ["AXSheet", "AXPopover", "AXDrawer"]

    static func attachedWindowIDs(parent: UInt32, pid: pid_t) -> Set<UInt32> {
        guard let w = window(id: parent, pid: pid) else { return [] }
        AXUIElementSetMessagingTimeout(w, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement] else { return [] }
        var out = Set<UInt32>()
        for c in children {
            guard let role = string(c, kAXRoleAttribute), attachedRoles.contains(role), let id = windowID(c), id != parent else { continue }
            out.insert(id)
        }
        return out
    }

    private struct NoAnswer: Error {}

    private static func read(_ e: AXUIElement, _ attribute: String) throws -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(e, 0.25)
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(e, attribute as CFString, &value) {
        case .success: return value
        case .cannotComplete: throw NoAnswer()
        default: return nil
        }
    }

    private static func element(_ e: AXUIElement, _ attribute: String) throws -> AXUIElement? {
        guard let v = try read(e, attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func family(of parent: UInt32, pid: pid_t, suspects: [WindowSnapshot]) -> (facts: [UInt32: WindowFacts], attached: Set<UInt32>)? {
        try? readFamily(of: parent, pid: pid, suspects: suspects.filter { $0.pid == pid })
    }

    private static func readFamily(of parent: UInt32, pid: pid_t, suspects: [WindowSnapshot]) throws -> (facts: [UInt32: WindowFacts], attached: Set<UInt32>) {
        let app = app(pid)
        var facts: [UInt32: WindowFacts] = [:]
        var attached = Set<UInt32>()
        for w in try read(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
            guard let id = windowID(w), id == parent || suspects.contains(where: { $0.id == id }) else { continue }
            facts[id] = try self.facts(w)
            if id == parent { try addSheets(of: w, to: &attached) }
        }
        attached.remove(parent)
        return (facts, attached)
    }

    private static func facts(_ w: AXUIElement) throws -> WindowFacts {
        let minimize = try element(w, kAXMinimizeButtonAttribute)
        return WindowFacts(subrole: try read(w, kAXSubroleAttribute) as? String,
                           modal: try read(w, kAXModalAttribute) as? Bool ?? false,
                           closeButton: try element(w, kAXCloseButtonAttribute) != nil,
                           minimizable: try minimize.map { try read($0, kAXEnabledAttribute) as? Bool ?? true } ?? false,
                           document: (try read(w, kAXDocumentAttribute) as? String)?.isEmpty == false,
                           identifier: try read(w, kAXIdentifierAttribute) as? String)
    }

    static func menuPath(at p: CGPoint, pid: pid_t) -> [MenuStep]? {
        let end = ProcessInfo.processInfo.systemUptime + MenuOwner.answerTime
        func hurry(_ e: AXUIElement) -> Bool {
            let left = end - ProcessInfo.processInfo.systemUptime
            guard left > 0.001 else { return false }
            return AXUIElementSetMessagingTimeout(e, Float(left)) == .success
        }
        let app = AXUIElementCreateApplication(pid)
        var hit: AXUIElement?
        guard hurry(app), AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &hit) == .success else { return nil }
        var path: [MenuStep] = []
        while let e = hit, path.count < MenuOwner.longestPath {
            var found: CFArray?
            let names = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXParentAttribute] as CFArray
            guard hurry(e), AXUIElementCopyMultipleAttributeValues(e, names, [], &found) == .success, let values = found as? [CFTypeRef], values.count == 4 else { return nil }
            let step = MenuStep(role: values[0] as? String, window: windowID(e), bounds: bounds(values[1], values[2]))
            path.append(step)
            hit = step.isWindow || CFGetTypeID(values[3]) != AXUIElementGetTypeID() ? nil : (values[3] as! AXUIElement)
        }
        return hit == nil && ProcessInfo.processInfo.systemUptime < end ? path : nil
    }

    private static func bounds(_ position: CFTypeRef, _ size: CFTypeRef) -> CGRect? {
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        return AXValueGetValue(position as! AXValue, .cgPoint, &r.origin) && AXValueGetValue(size as! AXValue, .cgSize, &r.size) ? r : nil
    }

    private static func addSheets(of e: AXUIElement, to attached: inout Set<UInt32>) throws {
        for c in try read(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            guard let role = try read(c, kAXRoleAttribute) as? String, attachedRoles.contains(role), let id = windowID(c),
                  attached.insert(id).inserted else { continue }
            try addSheets(of: c, to: &attached)
        }
    }

    static func isFullscreen(_ w: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, "AXFullScreen" as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    @discardableResult
    static func setFullscreen(_ w: AXUIElement, _ on: Bool) -> Bool {
        AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, (on ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef) == .success
    }

    static func isDialog(id: UInt32, pid: pid_t) -> Bool {
        guard let w = window(id: id, pid: pid) else { return false }
        if boolValue(w, kAXModalAttribute as String) == true { return true }
        return ["AXDialog", "AXSystemDialog"].contains(string(w, kAXSubroleAttribute as String) ?? "")
    }

    static func boolValue(_ e: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &value) == .success else { return nil }
        return value as? Bool
    }

    static func string(_ e: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func focusedElementPID() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(v as! AXUIElement, &pid) == .success ? pid : nil
    }

    static func focusedWindowID(pid: pid_t) -> UInt32? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app(pid), kAXFocusedWindowAttribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return windowID(v as! AXUIElement)
    }

    static func position(_ w: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    static func size(_ w: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    @discardableResult
    static func setPosition(_ w: AXUIElement, _ point: CGPoint) -> Bool {
        var p = point
        guard let v = AXValueCreate(.cgPoint, &p) else { return false }
        return AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) == .success
    }

    @discardableResult
    static func setSize(_ w: AXUIElement, _ size: CGSize) -> Bool {
        var s = size
        guard let v = AXValueCreate(.cgSize, &s) else { return false }
        return AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) == .success
    }
}
