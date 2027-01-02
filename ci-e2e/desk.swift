import AppKit
import ApplicationServices

typealias ElementWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
let elementWindow = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow"), to: ElementWindow.self)
func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil }
func string(_ e: AXUIElement, _ name: String) -> String { attribute(e, name) as? String ?? "" }
func kids(_ e: AXUIElement) -> [AXUIElement] { attribute(e, "AXChildren") as? [AXUIElement] ?? [] }
func element(_ e: AXUIElement, _ name: String) -> AXUIElement? { attribute(e, name).flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil } }
func windowID(_ e: AXUIElement) -> UInt32 { var id: UInt32 = 0; return elementWindow(e, &id) == .success ? id : 0 }
func frame(_ e: AXUIElement) -> CGRect {
    var r = CGRect.zero
    if let v = attribute(e, "AXPosition") { AXValueGetValue(v as! AXValue, .cgPoint, &r.origin) }
    if let v = attribute(e, "AXSize") { AXValueGetValue(v as! AXValue, .cgSize, &r.size) }
    return r
}
func box(_ r: CGRect) -> [String: Double] { ["x": r.minX, "y": r.minY, "w": r.width, "h": r.height] }
func post(_ type: CGEventType, _ p: CGPoint, _ b: CGMouseButton = .left) { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: b)?.post(tap: .cghidEventTap); usleep(70000) }
func windows() -> [[String: Any]] {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).map { w in
        let r = CGRect(dictionaryRepresentation: w["kCGWindowBounds"] as! CFDictionary) ?? .zero
        return ["id": w["kCGWindowNumber"] ?? 0, "pid": w["kCGWindowOwnerPID"] ?? 0, "layer": w["kCGWindowLayer"] ?? 0, "owner": w["kCGWindowOwnerName"] ?? "", "title": w["kCGWindowName"] ?? ""].merging(box(r)) { a, _ in a }
    }
}
func say(_ v: Any) { print(String(decoding: try! JSONSerialization.data(withJSONObject: v), as: UTF8.self)) }
func descendants(_ root: AXUIElement) -> [AXUIElement] {
    var out = [root], at = 0
    let end = Date().addingTimeInterval(6)
    while at < out.count, out.count < 900, Date() < end { out += kids(out[at]).prefix(60); at += 1 }
    return out
}

let args = CommandLine.arguments
let command = args[1]
if command == "windows" { say(windows()); exit(0) }
if command == "escape" { for d in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: d)?.post(tap: .cghidEventTap); usleep(50000) }; exit(0) }
guard let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == args[2] }) else { say(["error": "no app \(args[2])"]); exit(1) }
let app = AXUIElementCreateApplication(running.processIdentifier)
AXUIElementSetMessagingTimeout(app, 3)
switch command {
case "rightclick":
    let w = (attribute(app, "AXWindows") as? [AXUIElement] ?? []).first { string($0, "AXTitle").contains(args[3]) }!
    AXUIElementSetAttributeValue(app, "AXFrontmost" as CFString, kCFBooleanTrue)
    AXUIElementPerformAction(w, "AXRaise" as CFString); usleep(500000)
    let r = frame(w), p = CGPoint(x: r.minX + r.width * Double(args[4])!, y: r.minY + r.height * Double(args[5])!)
    post(.mouseMoved, p); post(.rightMouseDown, p, .right); post(.rightMouseUp, p, .right); usleep(700000)
    say(["x": p.x, "y": p.y])
case "move":
    let w = (attribute(app, "AXWindows") as? [AXUIElement] ?? []).first { string($0, "AXTitle").contains(args[3]) }!
    var p = CGPoint(x: Double(args[4])!, y: Double(args[5])!), s = CGSize(width: Double(args[6])!, height: Double(args[7])!)
    AXUIElementSetAttributeValue(w, "AXPosition" as CFString, AXValueCreate(.cgPoint, &p)!)
    AXUIElementSetAttributeValue(w, "AXSize" as CFString, AXValueCreate(.cgSize, &s)!); usleep(300000)
    say(box(frame(w)))
case "menubar", "icon":
    let bar = element(app, command == "icon" ? "AXExtrasMenuBar" : "AXMenuBar")!
    let item = command == "icon" ? kids(bar)[0] : kids(bar).first { string($0, "AXTitle") == args[3] }!
    if command == "menubar" { AXUIElementSetAttributeValue(app, "AXFrontmost" as CFString, kCFBooleanTrue); usleep(500000) }
    let r = frame(item), p = CGPoint(x: r.midX, y: r.midY)
    post(.mouseMoved, p); post(.leftMouseDown, p); post(.leftMouseUp, p); usleep(800000)
    say(box(r))
case "items":
    var out: [[String: Any]] = []
    for w in windows() where w["layer"] as? Int == 101 && w["pid"] as? Int32 == running.processIdentifier && (w["w"] as! Double) >= 24 {
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(app, Float((w["x"] as! Double) + (w["w"] as! Double) / 2), Float((w["y"] as! Double) + (w["h"] as! Double) / 2), &hit)
        while let e = hit, string(e, "AXRole") != "AXMenu" { hit = element(e, "AXParent") }
        let items = hit.map(kids) ?? []
        out.append(w.merging(["items": items.map { ["title": string($0, "AXTitle"), "frame": box(frame($0)), "enabled": attribute($0, "AXEnabled") as? Bool ?? false] as [String: Any] }]) { a, _ in a })
    }
    say(out)
case "find":
    let all = (attribute(app, "AXWindows") as? [AXUIElement] ?? []).flatMap(descendants)
    let found = all.filter { e in ["AXTitle", "AXDescription", "AXValue"].contains { string(e, $0) == args[3] } }
    say(found.map { e in ["role": string(e, "AXRole"), "window": windowID(e), "frame": box(frame(e))] as [String: Any] })
case "close":
    let w = (attribute(app, "AXWindows") as? [AXUIElement] ?? []).first { string($0, "AXTitle").contains(args[3]) }!
    say(["closed": AXUIElementPerformAction(element(w, "AXCloseButton")!, "AXPress" as CFString).rawValue])
case "press":
    let all = (attribute(app, "AXWindows") as? [AXUIElement] ?? []).filter { windowID($0) == UInt32(args[4])! }.flatMap(descendants)
    guard let button = all.first(where: { string($0, "AXTitle") == args[3] }) else { say(["error": "no \(args[3])"]); exit(1) }
    AXUIElementSetMessagingTimeout(button, 1)
    say(["pressed": AXUIElementPerformAction(button, "AXPress" as CFString).rawValue])
case "answers":
    AXUIElementSetMessagingTimeout(app, 1)
    let start = ProcessInfo.processInfo.systemUptime
    let title = element(app, "AXFocusedWindow").map { string($0, "AXTitle") } ?? "", focused = element(app, "AXFocusedUIElement") != nil
    say(["seconds": ProcessInfo.processInfo.systemUptime - start, "title": title, "element": focused, "front": NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier])
case "texts":
    say((attribute(app, "AXWindows") as? [AXUIElement] ?? []).flatMap(descendants).filter { string($0, "AXRole") == "AXTextArea" }.map { string($0, "AXValue") }.sorted())
default: exit(2)
}
