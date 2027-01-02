import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IONBF, 0)

typealias Connection = @convention(c) () -> Int32
typealias Query = @convention(c) (Int32, CFArray, Int32) -> Unmanaged<CFTypeRef>?
typealias Copy = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
typealias Advance = @convention(c) (CFTypeRef) -> Bool
typealias Number = @convention(c) (CFTypeRef) -> UInt32
typealias Associated = @convention(c) (Int32, UInt32) -> Unmanaged<CFArray>?
typealias ElementWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
func symbol<T>(_ name: String, _ type: T.Type) -> T? { dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) } }
let connection = symbol("SLSMainConnectionID", Connection.self)!()

struct Win { var id: UInt32; var pid: Int32; var layer: Int; var bounds: CGRect; var owner: String }
func windows() -> [Win] {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).map {
        Win(id: $0["kCGWindowNumber"] as? UInt32 ?? 0, pid: $0["kCGWindowOwnerPID"] as? Int32 ?? 0, layer: $0["kCGWindowLayer"] as? Int ?? 0,
            bounds: CGRect(dictionaryRepresentation: $0["kCGWindowBounds"] as! CFDictionary) ?? .zero, owner: $0["kCGWindowOwnerName"] as? String ?? "")
    }
}
func parent(_ id: UInt32) -> UInt32 {
    guard let r = symbol("SLSWindowQueryWindows", Query.self)!(connection, [NSNumber(value: id)] as CFArray, 1)?.takeRetainedValue(),
          let w = symbol("SLSWindowQueryResultCopyWindows", Copy.self)!(r)?.takeRetainedValue(), symbol("SLSWindowIteratorAdvance", Advance.self)!(w) else { return 0 }
    return withExtendedLifetime(r) { symbol("SLSWindowIteratorGetParentID", Number.self)!(w) }
}
func associated(_ id: UInt32) -> String { symbol("SLSCopyAssociatedWindows", Associated.self)?(connection, id).map { "\(($0.takeRetainedValue() as? [NSNumber] ?? []).map(\.uint32Value))" } ?? "-" }
func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil }
func element(_ e: AXUIElement, _ name: String) -> AXUIElement? { attribute(e, name).flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil } }
func windowID(_ e: AXUIElement) -> UInt32 { var id: UInt32 = 0; return symbol("_AXUIElementGetWindow", ElementWindow.self)!(e, &id) == .success ? id : 0 }
func role(_ e: AXUIElement) -> String { attribute(e, "AXRole") as? String ?? "?" }
func frame(_ e: AXUIElement) -> CGRect {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = attribute(e, "AXPosition") { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = attribute(e, "AXSize") { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return CGRect(origin: p, size: s)
}
func brief(_ r: CGRect) -> String { "\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))" }
func pid(_ e: AXUIElement) -> Int32 { var p: Int32 = 0; AXUIElementGetPid(e, &p); return p }
func chain(_ start: AXUIElement) -> String {
    var out: [String] = [], at: AXUIElement? = start
    while let e = at, out.count < 30 {
        let r = role(e)
        out.append("\(r)#\(windowID(e))" + (r == "AXMenu" ? "[\(brief(frame(e)))]" : ""))
        at = element(e, "AXParent")
    }
    return out.joined(separator: " < ") + " | AXWindow \(element(start, "AXWindow").map { "#\(windowID($0))" } ?? "none") top \(element(start, "AXTopLevelUIElement").map { "\(role($0))#\(windowID($0))" } ?? "none")"
}
func post(_ type: CGEventType, _ p: CGPoint, _ b: CGMouseButton = .left) { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: b)?.post(tap: .cghidEventTap); usleep(60000) }
func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) { for d in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: d); e?.flags = flags; e?.post(tap: .cghidEventTap); usleep(40000) } }
func menus() -> [Win] { windows().filter { $0.layer == 101 && $0.bounds.width >= 24 && $0.bounds.height >= 24 } }
func hit(_ app: AXUIElement, _ p: CGPoint) -> (AXUIElement?, AXError) { var e: AXUIElement?; let r = AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &e); return (e, r) }
func names() -> String { windows().filter { $0.layer == 0 }.map { "#\($0.id)" }.joined(separator: " ") }

func report(_ title: String, _ target: Int32) {
    let found = menus()
    print("  \(title): \(found.count) menu window(s)")
    for m in found {
        let app = AXUIElementCreateApplication(m.pid)
        AXUIElementSetMessagingTimeout(app, 1)
        let started = ProcessInfo.processInfo.systemUptime
        let (e, r) = hit(app, CGPoint(x: m.bounds.midX, y: m.bounds.midY))
        let took = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        print("    #\(m.id) \(m.owner)\(m.pid == target ? "" : " OTHER PID \(m.pid)") [\(brief(m.bounds))] parent \(parent(m.id)) associated \(associated(m.id)) \(took) ms\n      at centre: \(e.map { "pid \(pid($0)) " + chain($0) } ?? "nothing (\(r.rawValue))")")
        let (e2, r2) = hit(app, CGPoint(x: m.bounds.midX, y: m.bounds.minY + 2))
        print("      at top edge: \(e2.map { chain($0) } ?? "nothing (\(r2.rawValue))")")
        let (e3, _) = hit(AXUIElementCreateSystemWide(), CGPoint(x: m.bounds.midX, y: m.bounds.midY))
        print("      systemwide: \(e3.map { "pid \(pid($0)) " + chain($0) } ?? "nothing")")
    }
    let app = AXUIElementCreateApplication(target)
    if let f = element(app, "AXFocusedUIElement") {
        print("    focused: \(chain(f))")
        if let s = element(f, "AXShownMenuUIElement") { print("    shown menu of focused: \(chain(s))") }
    }
    if let w = element(app, "AXFocusedWindow") { print("    focused window #\(windowID(w))") }
    let kids = (attribute(app, "AXChildren") as? [AXUIElement] ?? []).map { "\(role($0))#\(windowID($0))" }
    print("    app children: \(kids.joined(separator: " "))")
}
func submenu(_ title: String, _ target: Int32) {
    guard let m = menus().first else { return }
    let app = AXUIElementCreateApplication(m.pid)
    var at = hit(app, CGPoint(x: m.bounds.midX, y: m.bounds.midY)).0
    while let e = at, role(e) != "AXMenu" { at = element(e, "AXParent") }
    guard let menu = at, let item = (attribute(menu, "AXChildren") as? [AXUIElement])?.first(where: { !((attribute($0, "AXChildren") as? [AXUIElement]) ?? []).isEmpty }) else { print("  no item with a submenu"); return }
    let f = frame(item)
    post(.mouseMoved, CGPoint(x: f.midX - 5, y: f.midY)); post(.mouseMoved, CGPoint(x: f.midX, y: f.midY)); usleep(1200000)
    report("\(title) with the submenu of \(attribute(item, "AXTitle") as? String ?? "?")", target)
}
func descendants(_ root: AXUIElement) -> [AXUIElement] {
    var out = [root], at = 0
    let end = Date().addingTimeInterval(5)
    while at < out.count, out.count < 600, Date() < end { out += (attribute(out[at], "AXChildren") as? [AXUIElement] ?? []).prefix(40); at += 1 }
    return out
}
func escape() { for _ in 0..<3 where !menus().isEmpty { key(53); usleep(200000) }; if !menus().isEmpty { print("  still open: \(menus().count)") } }
func rightClick(_ p: CGPoint) { post(.mouseMoved, p); post(.rightMouseDown, p, .right); post(.rightMouseUp, p, .right) }

print("trusted \(AXIsProcessTrusted()) macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
for name in CommandLine.arguments.dropFirst() {
    guard let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == name || $0.localizedName == name }) else { print("== \(name): not running"); continue }
    let target = running.processIdentifier, app = AXUIElementCreateApplication(target)
    AXUIElementSetMessagingTimeout(app, 1)
    AXUIElementSetAttributeValue(app, "AXFrontmost" as CFString, kCFBooleanTrue); sleep(1)
    let own = windows().filter { $0.pid == target && $0.layer == 0 && $0.bounds.width > 200 && $0.bounds.height > 150 }
    print("== \(name) windows \(own.map { "#\($0.id) \(brief($0.bounds))" })")
    guard let front = own.first else { continue }
    if name == "lab" {
        for w in own {
            guard let ax = (attribute(app, "AXWindows") as? [AXUIElement])?.first(where: { windowID($0) == w.id }) else { continue }
            for pad in descendants(ax) {
                guard let how = attribute(pad, "AXDescription") as? String, ["menuForEvent", "popUpContextMenu", "popUpInView", "popUpInNothing"].contains(how) else { continue }
                let f = frame(pad)
                rightClick(CGPoint(x: f.midX, y: f.midY)); usleep(800000)
                report("\(how) in #\(w.id)", target)
                submenu(how, target); escape()
            }
        }
        if let extras = element(app, "AXExtrasMenuBar"), let item = (attribute(extras, "AXChildren") as? [AXUIElement])?.first {
            let f = frame(item)
            print("  status item \(brief(f))")
            post(.mouseMoved, CGPoint(x: f.midX, y: f.midY)); post(.leftMouseDown, CGPoint(x: f.midX, y: f.midY)); post(.leftMouseUp, CGPoint(x: f.midX, y: f.midY)); usleep(900000)
            report("menu bar icon", target); submenu("menu bar icon", target); escape()
        } else { print("  no status item") }
    }
    for w in own.prefix(2) {
        let others = own.filter { $0.id != w.id }
        let spots = [0.6, 0.3, 0.8, 0.15].flatMap { x in [0.6, 0.4, 0.8].map { CGPoint(x: w.bounds.minX + w.bounds.width * x, y: w.bounds.minY + w.bounds.height * $0) } }
        guard let spot = spots.first(where: { p in w.id == front.id || !others.contains { $0.bounds.contains(p) } }) else { print("  #\(w.id) is covered"); continue }
        let clicked = ProcessInfo.processInfo.systemUptime
        rightClick(spot)
        var first = "", since = 0
        for _ in 0..<40 {
            if let m = menus().first(where: { $0.pid == target }), let e = hit(app, CGPoint(x: m.bounds.midX, y: m.bounds.midY)).0, role(e).hasPrefix("AXMenu") {
                since = Int((ProcessInfo.processInfo.systemUptime - clicked) * 1000); first = role(e); break
            }
            usleep(20000)
        }
        print("  first menu answer \(first) after \(since) ms"); usleep(700000)
        report("right-click in #\(w.id) at \(Int(spot.x)),\(Int(spot.y))", target)
        submenu("right-click", target); escape()
    }
    let spot = CGPoint(x: front.bounds.minX + front.bounds.width * 0.6, y: front.bounds.minY + front.bounds.height * 0.6)
    post(.leftMouseDown, spot); post(.leftMouseUp, spot); key(36, .maskControl); usleep(900000)
    report("Control-Return", target); escape()
    if let bar = element(app, "AXMenuBar"), let items = attribute(bar, "AXChildren") as? [AXUIElement], items.count > 1 {
        let f = frame(items[min(3, items.count - 1)]), p = CGPoint(x: f.midX, y: f.midY)
        post(.mouseMoved, p); post(.leftMouseDown, p); post(.leftMouseUp, p); usleep(900000)
        report("menu bar", target); submenu("menu bar", target); escape()
    }
    if let window = element(app, "AXFocusedWindow"), let b = descendants(window).first(where: { ["AXPopUpButton", "AXMenuButton"].contains(role($0)) }) {
        let f = frame(b), p = CGPoint(x: f.midX, y: f.midY)
        post(.mouseMoved, p); post(.leftMouseDown, p); post(.leftMouseUp, p); usleep(900000)
        report("\(role(b)) \(attribute(b, "AXTitle") as? String ?? "")", target); escape()
    } else { print("  no pop-up button") }
}
