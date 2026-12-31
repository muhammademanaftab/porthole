import AppKit
import ApplicationServices
import PortholeCore

struct GuestWindows {
    var window: UInt32
    var family: () -> Set<UInt32>
    var refresh: () -> Bool
}

@MainActor
final class InputInjector {
    private let source: CGEventSource? = PortholeEventTag.source()
    private var held = HeldInput()
    private var pace = GuestPace()
    private var presses = GuestPresses()
    private var slowApps = SlowApps()
    private var menuPace = GuestPace()
    private var menus: WindowTree?
    private var menuOwners = MenuOwners()
    var guestMayPaste: (String) -> Bool = { _ in false }
    var guestRefused: (String, String) -> Void = { _, _ in }
    private var axWindows: [UInt32: AXUIElement] = [:]
    let textBatch = TextBatch.units()
    static let resizeTimeout: Float = 0.25

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func handle(_ m: Message, from who: String, guest: GuestWindows? = nil) {
        guard let id = m.win, let live = LiveWindow.lookup(id) else { return }
        let focus: () -> Void = { [weak self] in self?.focus(id: id, live: live) }
        if let guest, m.t == .key || m.t == .text, !guestMayType(m, from: who, windows: guest) { return }
        let target: ((CGPoint) -> GuestPointer.Target)? = guest.map { guest in
            { [weak self] in self?.target(at: $0, window: guest.window, companions: guest.family()) ?? .elsewhere }
        }
        switch m.t {
        case .mouse: mouse(m, from: who, window: id, bounds: live.bounds, focus: focus, target: target, refresh: guest?.refresh ?? { true })
        case .scroll: scroll(m, bounds: live.bounds, target: target)
        case .key: key(m, from: who, window: id, guest: guest != nil, focus: guest == nil ? focus : {})
        case .text: text(m, focus: guest == nil ? focus : {})
        case .resize: break
        default: break
        }
    }

    func handle(_ m: Message, from who: String, screen id: UInt32, bounds: CGRect) {
        guard WholeMac.acceptsInput(m.t) else { return }
        let none: () -> Void = {}
        switch m.t {
        case .mouse: mouse(m, from: who, window: id, bounds: bounds, focus: none)
        case .scroll: scroll(m, bounds: bounds)
        case .key: key(m, from: who, window: id, focus: none)
        case .text: text(m, focus: none)
        default: break
        }
    }

    private func target(at p: CGPoint, window id: UInt32, companions: Set<UInt32>) -> GuestPointer.Target {
        let flipped = NSPoint(x: p.x, y: CGDisplayBounds(CGMainDisplayID()).height - p.y)
        let hit = NSWindow.windowNumber(at: flipped, belowWindowWithWindowNumber: 0)
        let target = GuestPointer.target(at: p, on: windowSnapshot(UInt32(clamping: hit)), window: id, companions: companions,
                                         opener: { naming(WindowParents.tree([$0]), window: id, family: companions).opener(of: $0.id) })
        guard target == .companion else { return target }
        return NSWindow.windowNumber(at: flipped, belowWindowWithWindowNumber: 0) == hit ? target : .elsewhere
    }

    func sawWindows(_ tree: WindowTree) {
        menus = tree
        menuOwners.keep(onScreen: tree.ids)
    }

    func naming(_ tree: WindowTree, owners pids: Set<pid_t>) -> WindowTree {
        var tree = tree
        tree.nameOwners { pids.contains($0.pid) ? owner(of: $0) : nil }
        return tree
    }

    private func naming(_ tree: WindowTree, window: UInt32, family: Set<UInt32>) -> WindowTree {
        guard tree.hasLooseMenus else { return tree }
        return naming(tree, owners: Set(family.union([window]).compactMap { windowSnapshot($0)?.pid }))
    }

    private func owner(of menu: WindowSnapshot) -> UInt32? {
        menuOwners.owner(of: menu, now: { ProcessInfo.processInfo.systemUptime }) {
            guard mayAsk(menu.pid) else { return nil }
            let start = ProcessInfo.processInfo.systemUptime
            defer { slowApps.asked(menu.pid, from: start, to: ProcessInfo.processInfo.systemUptime) }
            return AXWindows.menuPath(at: CGPoint(x: menu.bounds.midX, y: menu.bounds.midY), pid: menu.pid)
                .flatMap { MenuOwner.window(of: menu, path: $0, lookup: windowSnapshot) }
        }
    }

    private func guestRaise(_ focus: () -> Void, until done: () -> Bool = { true }) {
        let start = ProcessInfo.processInfo.systemUptime
        guard pace.mayWork(now: start) else { return }
        focus()
        while !done(), ProcessInfo.processInfo.systemUptime - start < GuestPace.longestWait { usleep(5000) }
        pace.worked(from: start, to: ProcessInfo.processInfo.systemUptime)
    }

    private func guestPoint(_ kind: Message.MouseKind, at p: CGPoint, button: HeldInput.Item, from who: String, window id: UInt32,
                            target: (CGPoint) -> GuestPointer.Target, refresh: () -> Bool, focus: () -> Void) -> CGPoint? {
        if kind == .down, target(p) != .elsewhere || refresh(), target(p) != .companion { guestRaise(focus) { target(p) != .elsewhere } }
        let pressedElsewhere = (kind == .drag || kind == .up) && held.window(of: button, by: who) != id
        let landed = GuestPointer.point(kind, at: p, allowed: !pressedElsewhere && target(p) != .elsewhere, last: held.point(of: button, by: who))
        if kind == .down { presses.pressed(who, landed: landed != nil) }
        if landed == nil { Log.debug("input: dropped a guest's \(kind.rawValue) because something else is there") }
        return landed
    }

    private func guestMayType(_ m: Message, from who: String, windows: GuestWindows) -> Bool {
        let id = windows.window
        guard let live = LiveWindow.lookup(id) else { return false }
        if m.t == .key, let code = m.code {
            if m.down == false { return held.isHeld(.key(code), by: who) }
            let mods = Modifiers(rawValue: m.mods ?? 0).union(held.modifiers())
            let character = GuestKeys.character(for: code)
            if GuestKeys.isSystemShortcut(code: code, character: character, shifted: GuestKeys.character(for: code, with: .shift), mods: mods) {
                guestRefused(who, "a system shortcut (key \(code))")
                return false
            }
            if Modifiers.flagKeyCodes.contains(code) { return hasKeyboard(id, owner: live.pid, family: windows.family()) }
            if GuestKeys.isPaste(code: code, character: character, mods: mods), !guestMayPaste(who) {
                guestRefused(who, "a paste; the clipboard doesn't hold its text")
                return false
            }
        }
        guard presses.mayType(who) else {
            Log.debug("input: dropped a guest's typing because its last click didn't land")
            return false
        }
        if hasKeyboard(id, owner: live.pid, family: windows.family()) { return true }
        guard !foreignMenu(id, family: windows.family()) else {
            Log.debug("input: dropped a guest's typing because a menu that isn't window \(id)'s is open")
            return false
        }
        guard mayAsk(live.pid) else {
            Log.debug("input: dropped a guest's typing because the app of window \(id) answers too slowly")
            return false
        }
        _ = windows.refresh()
        if hasKeyboard(id, owner: live.pid, family: windows.family()) { return true }
        guestRaise { activate(live.pid) }
        let ok = hasKeyboard(id, owner: live.pid, family: windows.family())
        if !ok { Log.debug("input: dropped a guest's typing because window \(id) doesn't have the keyboard") }
        return ok
    }

    private func mayAsk(_ pid: pid_t) -> Bool { slowApps.mayAsk(pid, now: ProcessInfo.processInfo.systemUptime) }

    func unlessSlow<T>(_ id: UInt32, _ work: () -> T?) -> T? {
        guard let live = LiveWindow.lookup(id), mayAsk(live.pid) else { return nil }
        let start = ProcessInfo.processInfo.systemUptime
        defer { slowApps.asked(live.pid, from: start, to: ProcessInfo.processInfo.systemUptime) }
        return work()
    }

    private func foreignMenu(_ id: UInt32, family: Set<UInt32>) -> Bool {
        let start = ProcessInfo.processInfo.systemUptime
        if menuPace.mayWork(now: start) {
            menus = WindowParents.tree(HostRoom.onScreenWindows().filter { $0.layer == GuestPointer.menuLayer })
            menuPace.worked(from: start, to: ProcessInfo.processInfo.systemUptime)
        }
        return menus.map { GuestKeys.foreignMenu(in: naming($0, window: id, family: family), window: id, family: family) } ?? false
    }

    private func hasKeyboard(_ id: UInt32, owner: pid_t, family: Set<UInt32>) -> Bool {
        guard !foreignMenu(id, family: family) else { return false }
        guard mayAsk(owner), NSWorkspace.shared.frontmostApplication?.processIdentifier == owner else { return false }
        let start = ProcessInfo.processInfo.systemUptime
        defer { slowApps.asked(owner, from: start, to: ProcessInfo.processInfo.systemUptime) }
        guard let focused = AXWindows.focusedWindowID(pid: owner) else { return false }
        let owners = family.compactMap { member in windowSnapshot(member).map { (member, $0.pid) } }
        let element = AXWindows.focusedElementPID()
        let service = element.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        return GuestKeys.mayType(frontmostPID: owner, focusedWindow: focused, focusedElementPID: element,
                                 inPanelService: service.map(CompanionRules.isPanelService) ?? false, window: id, owner: owner, family: Dictionary(uniqueKeysWithValues: owners))
    }

    func releaseKeysWithoutKeyboard(of isGuest: (String) -> Bool, home: (UInt32) -> UInt32?, family: (UInt32) -> Set<UInt32>) {
        for holder in held.keyHolders where isGuest(holder.who) {
            if let home = home(holder.window), let live = LiveWindow.lookup(home), hasKeyboard(home, owner: live.pid, family: family(home)) { continue }
            Log.debug("input: letting go of the keys guest \(holder.who) held; window \(holder.window) lost the keyboard")
            releaseHeld(by: holder.who, window: holder.window)
        }
    }

    private func activate(_ pid: pid_t) {
        AXUIElementSetAttributeValue(AXWindows.app(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    private func focus(id: UInt32, live: LiveWindow) {
        guard windowSnapshot(id)?.layer != GuestPointer.menuLayer else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if front == live.pid && AXWindows.focusedWindowID(pid: live.pid) == id { return }
        activate(live.pid)
        if let w = AXWindows.window(id: id, pid: live.pid) {
            AXUIElementSetMessagingTimeout(w, 0.5)
            AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(w, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        }
    }

    func isRelease(_ m: Message, from who: String) -> Bool { held.isRelease(m, by: who) }

    func releaseHeld(by who: String? = nil, window: UInt32? = nil) {
        if let who, window == nil { presses.left(who) }
        let releases = held.drop(by: who, window: window)
        for e in InjectedRelease.events(releases, mods: held.modifiers(), source: source) { e.post(tap: .cghidEventTap) }
    }

    private func mouse(_ m: Message, from who: String, window id: UInt32, bounds: CGRect, focus: () -> Void,
                       target: ((CGPoint) -> GuestPointer.Target)? = nil, refresh: () -> Bool = { true }) {
        var p = globalPoint(nx: m.x ?? 0.5, ny: m.y ?? 0.5, windowBounds: bounds)
        let btn = MouseMapping.number(m)
        let kind = m.kind ?? .move
        if let target {
            guard let landed = guestPoint(kind, at: GuestPointer.inside(p, bounds), button: .button(btn), from: who, window: id, target: target,
                                          refresh: refresh, focus: focus) else { return }
            p = landed
        }
        if kind != .move, WholeMac.blocksInjectedClick(at: p, guarded: WholeMacPrompt.guarded + GuardedPanel.visibleFrames()) {
            guard kind == .up, let last = held.point(of: .button(btn), by: who) else {
                Log.info("input: dropped a viewer click on the Whole Mac question")
                return
            }
            p = last
        }
        switch kind {
        case .down:
            if target == nil { focus() }
            held.press(.button(btn), by: who, window: id, at: p)
        case .up:
            held.release(.button(btn), by: who)
        case .drag:
            held.move(.button(btn), by: who, to: p)
        case .move:
            break
        }
        guard let e = CGEvent(mouseEventSource: source, mouseType: MouseMapping.eventType(kind, button: btn),
                              mouseCursorPosition: p, mouseButton: MouseMapping.button(btn)) else { return }
        if let clicks = MouseMapping.clickState(m.clicks) { e.setIntegerValueField(.mouseEventClickState, value: clicks) }
        e.flags = flags(m.mods)
        e.post(tap: .cghidEventTap)
    }

    private func scroll(_ m: Message, bounds: CGRect, target: ((CGPoint) -> GuestPointer.Target)? = nil) {
        var p = globalPoint(nx: m.x ?? 0.5, ny: m.y ?? 0.5, windowBounds: bounds)
        if let target {
            p = GuestPointer.inside(p, bounds)
            guard target(p) != .elsewhere else { return }
        }
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        let (wheel1, wheel2) = MouseMapping.wheelDeltas(dx: m.dx, dy: m.dy)
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                              wheel1: wheel1, wheel2: wheel2, wheel3: 0) else { return }
        e.location = p
        e.post(tap: .cghidEventTap)
    }

    private func flags(_ mods: UInt32?) -> CGEventFlags {
        Modifiers(rawValue: mods ?? 0).cgEventFlags
    }

    private func key(_ m: Message, from who: String, window id: UInt32, guest: Bool = false, focus: () -> Void) {
        guard let code = m.code else { return }
        let down = m.down ?? true
        let asked = Modifiers(rawValue: m.mods ?? 0)
        let modifierFlags = guest ? held.modifierFlags(code: code, down: down, asked: asked, by: who) : asked
        if down { held.press(.key(code), by: who, window: id, mods: asked) } else { held.release(.key(code), by: who) }
        if Modifiers.flagKeyCodes.contains(code) {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
            e.type = .flagsChanged
            e.flags = modifierFlags.cgEventFlags
            e.post(tap: .cghidEventTap)
            return
        }
        if down { focus() }
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        e.flags = flags(m.mods)
        e.post(tap: .cghidEventTap)
    }

    private func text(_ m: Message, focus: () -> Void) {
        guard let s = m.s, !s.isEmpty else { return }
        focus()
        let pieces = TextBatch.pieces(TextBatch.limited(s), maxUnits: textBatch)
        for e in InjectedText.events(pieces, source: source) { e.post(tap: .cghidEventTap) }
        Log.debug("text: \(s.utf16.count) UTF-16 units typed as \(pieces.count) key pair(s), batch \(textBatch)")
    }

    func typeIntoLockScreen(_ password: String, stillLocked: () -> Bool) async -> Bool {
        guard stillLocked() else { return false }
        return await LockScreenTyping.post(LockScreenTyping.sequence(password, source: source), stillLocked: stillLocked,
                                           post: { $0.post(tap: .cghidEventTap) },
                                           pause: { try? await Task.sleep(nanoseconds: 6_000_000) })
    }

    func resize(_ m: Message, limit: Double) -> (asked: CGSize, actual: CGSize)? {
        guard let id = m.win, let live = LiveWindow.lookup(id), let asked = resizeTarget(w: m.w, h: m.h, limit: limit) else { return nil }
        let plan = ResizePlan.make(window: live.bounds, asked: asked, areas: Self.usableAreas())
        for attempt in 0..<2 {
            guard let ax = axWindow(id, pid: live.pid) else {
                Log.info("resize: window \(id) of pid \(live.pid) has no accessibility element")
                return nil
            }
            if let origin = plan.origin { AXWindows.setPosition(ax, origin) }
            if AXWindows.setSize(ax, plan.size) || attempt == 1 { return (asked, AXWindows.size(ax) ?? plan.size) }
            axWindows[id] = nil
        }
        return nil
    }

    private func axWindow(_ id: UInt32, pid: pid_t) -> AXUIElement? {
        if let cached = axWindows[id] { return cached }
        guard let w = AXWindows.window(id: id, pid: pid) else { return nil }
        AXUIElementSetMessagingTimeout(w, Self.resizeTimeout)
        axWindows[id] = w
        return w
    }

    func forget(_ id: UInt32) {
        releaseHeld(window: id)
        axWindows[id] = nil
    }

    static func usableAreas() -> [CGRect] {
        guard let primary = NSScreen.screens.first?.frame.height else { return [] }
        return NSScreen.screens.map { s in
            let v = s.visibleFrame
            return CGRect(x: v.minX, y: primary - v.maxY, width: v.width, height: v.height)
        }
    }
}
