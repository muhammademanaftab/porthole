import AppKit

final class Pad: NSView {
    let how: String
    let make: () -> NSMenu
    init(_ frame: NSRect, _ how: String, _ make: @escaping () -> NSMenu) { self.how = how; self.make = make; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) { NSColor.systemTeal.setFill(); bounds.fill(); (how as NSString).draw(at: NSPoint(x: 6, y: 6)) }
    override func menu(for event: NSEvent) -> NSMenu? { how == "menuForEvent" ? make() : nil }
    override func rightMouseDown(with e: NSEvent) {
        switch how {
        case "popUpContextMenu": NSMenu.popUpContextMenu(make(), with: e, for: self)
        case "popUpInView": make().popUp(positioning: nil, at: convert(e.locationInWindow, from: nil), in: self)
        case "popUpInNothing": make().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        default: super.rightMouseDown(with: e)
        }
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { how }
}

func menu(_ name: String) -> NSMenu {
    let m = NSMenu(title: name)
    m.addItem(withTitle: "\(name) one", action: #selector(Desk.pick(_:)), keyEquivalent: "")
    let more = m.addItem(withTitle: "\(name) more", action: nil, keyEquivalent: "")
    let sub = NSMenu(title: "\(name) sub")
    for i in 1...4 { sub.addItem(withTitle: "\(name) sub \(i)", action: #selector(Desk.pick(_:)), keyEquivalent: "") }
    more.submenu = sub
    for i in 2...5 { m.addItem(withTitle: "\(name) \(i)", action: #selector(Desk.pick(_:)), keyEquivalent: "") }
    for i in m.items + sub.items where i.submenu == nil { i.target = desk }
    return m
}

final class Desk: NSObject, NSTextViewDelegate {
    var state: [String: String] = [:]
    let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LAB_OUT"] ?? "/tmp/lab.json")
    func note(_ k: String, _ v: String) { state[k] = v; try? JSONSerialization.data(withJSONObject: state).write(to: out) }
    func textDidChange(_ n: Notification) { note("text", (n.object as? NSTextView)?.string ?? "") }
    @objc func pick(_ i: NSMenuItem) { note("picked", i.title) }
    @objc func alert() {
        let a = NSAlert()
        a.messageText = "A lab alert"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        field.setAccessibilityLabel("alert field")
        a.accessoryView = field
        a.addButton(withTitle: "Take"); a.addButton(withTitle: "Cancel")
        note("alert", "open")
        let r = a.runModal()
        note("alert", (r == .alertFirstButtonReturn ? "take " : "cancel ") + field.stringValue)
    }
    @objc func openPanel() {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LAB_FILES"] ?? "/tmp")
        note("open", "open")
        p.begin { r in self.note("open", r == .OK ? "chose " + (p.url?.lastPathComponent ?? "") : "cancelled") }
    }
}
let desk = Desk()
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let bar = NSMenu()
for name in ["App", "Bar"] { let i = bar.addItem(withTitle: name, action: nil, keyEquivalent: ""); i.submenu = menu(name); i.submenu?.title = name }
app.mainMenu = bar
let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
status.button?.title = "LAB"
status.menu = menu("Status")
var kept: [NSWindow] = []
for (n, x) in [("lab one", 60), ("lab two", 520)] {
    let w = NSWindow(contentRect: NSRect(x: x, y: 260, width: 420, height: 320), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    w.title = n
    for (i, how) in ["menuForEvent", "popUpContextMenu", "popUpInView", "popUpInNothing"].enumerated() {
        w.contentView?.addSubview(Pad(NSRect(x: 10, y: 10 + i * 60, width: 180, height: 50), how) { menu(how) })
    }
    let b = NSPopUpButton(frame: NSRect(x: 210, y: 20, width: 180, height: 30), pullsDown: false)
    b.addItems(withTitles: ["pop one", "pop two", "pop three"])
    w.contentView?.addSubview(b)
    let t = NSTextView(frame: NSRect(x: 210, y: 70, width: 190, height: 180))
    t.string = "some words here"
    t.delegate = desk
    t.setAccessibilityLabel("text")
    let one = NSButton(title: "Alert", target: desk, action: #selector(Desk.alert)); one.frame = NSRect(x: 210, y: 270, width: 90, height: 30)
    let two = NSButton(title: "Open", target: desk, action: #selector(Desk.openPanel)); two.frame = NSRect(x: 300, y: 270, width: 90, height: 30)
    w.contentView?.addSubview(one); w.contentView?.addSubview(two)
    w.contentView?.addSubview(t)
    w.makeKeyAndOrderFront(nil)
    kept.append(w)
}
app.activate(ignoringOtherApps: true)
app.run()
