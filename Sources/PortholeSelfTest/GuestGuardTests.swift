import AppKit
import CoreGraphics
import PortholeCore

func guestGuardTests() {
    injectedTextTests()
    injectedReleaseTests()
    trackSenderTests()
    roomGateTests()
    askThrottleTests()
    injectedClickTests()
    guestPointerTests()
    guestPaceTests()
    guestModifierTests()
    guestPasteTests()
    guestRequestLimitTests()
    guestMenuTests()
    menuOwnerTests()
    looseMenuTests()
    menuOwnersTests()
}

private func injectedTextTests() {
    let source = PortholeEventTag.source()
    check("injected text: the host's event source is tagged", source?.userData == PortholeEventTag.value)
    let events = InjectedText.events([.text(Array("hi".utf16)), .newline, .text(Array("👋".utf16))], source: source)
    expect("injected text: a key pair per piece", events.count, 6)
    check("injected text: text and Return events carry empty flags, so held ⌘⌥⇧ don't turn typing into shortcuts",
          events.allSatisfy { $0.flags.intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl]).isEmpty })
    check("injected text: every event still carries the Porthole tag", events.allSatisfy { PortholeEventTag.isInjected($0) })
    check("injected text: Return is key code 36", events[2].getIntegerValueField(.keyboardEventKeycode) == 36 && events[3].getIntegerValueField(.keyboardEventKeycode) == 36)
    check("injected text: downs and ups alternate", events.enumerated().allSatisfy { i, e in (e.type == .keyDown) == (i % 2 == 0) })
    var len = 0
    var buf = [UniChar](repeating: 0, count: 8)
    events[0].keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &len, unicodeString: &buf)
    expect("injected text: the text rides in the event", String(utf16CodeUnits: buf, count: len), "hi")
    check("injected text: an untagged event is not ours", !PortholeEventTag.isInjected(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)))
    check("injected text: no event is not ours", !PortholeEventTag.isInjected(nil as CGEvent?))

    let ups = ViewerInput.modifierReleases(win: 4, flags: [.command, .option, .shift])
    expect("paste as keystrokes: the viewer lets go of ⌘⌥⇧ before the text", ups.map(\.code), [55, 58, 56])
    check("paste as keystrokes: the releases are key-ups with no modifiers", ups.allSatisfy { $0.t == .key && $0.down == false && $0.mods == 0 && $0.win == 4 })
    expect("paste as keystrokes: nothing held, nothing released", ViewerInput.modifierReleases(win: 4, flags: []).count, 0)
    expect("paste as keystrokes: Control too", ViewerInput.modifierReleases(win: 4, flags: .control).map(\.code), [59])
}

private func injectedReleaseTests() {
    let releases = [HeldInput.Release(item: .button(1), point: CGPoint(x: 30, y: 40)), .init(item: .key(13), point: .zero), .init(item: .key(55), point: .zero)]
    let events = InjectedRelease.events(releases, mods: [.shift], source: PortholeEventTag.source())
    expect("injected release: a mouse up, a key up and a modifier change", events.map(\.type), [.rightMouseUp, .keyUp, .flagsChanged])
    expect("injected release: the button goes up at its own point", events.first?.location, CGPoint(x: 30, y: 40))
    expect("injected release: the keys are the ones that were held", events.dropFirst().map { $0.getIntegerValueField(.keyboardEventKeycode) }, [13, 55])
    let flags: CGEventFlags = [.maskCommand, .maskAlternate, .maskShift, .maskControl]
    check("injected release: only modifiers someone still holds stay on", events.dropFirst().allSatisfy { $0.flags.intersection(flags) == .maskShift })
    check("injected release: every event carries the Porthole tag", events.allSatisfy { PortholeEventTag.isInjected($0) })
}

private func trackSenderTests() {
    let open = TrackGrantPlan(allParticipantsAllowed: true, grants: [])
    let closed = TrackGrantPlan(allParticipantsAllowed: false, grants: [TrackGrant(participantSid: "PA_mac", allTracks: true, trackSids: [])])
    var s = TrackPlanSender()
    check("track sender: the server starts open, so an open plan isn't sent", !s.shouldSend(open))
    check("track sender: a closed plan is sent", s.shouldSend(closed))
    s.sending(closed)
    check("track sender: the same plan isn't sent twice", !s.shouldSend(closed))
    check("track sender: reopening is sent", s.shouldSend(open))
    s.failed()
    check("track sender: after a failed send the open plan is sent again, so owners aren't left out", s.shouldSend(open) && s.mustRetry)
    check("track sender: after a failed send even the same closed plan is resent", s.shouldSend(closed))
    s.sending(open)
    check("track sender: once resent, it settles", !s.shouldSend(open) && !s.mustRetry)
}

private func roomGateTests() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let link = ShareLink(id: "0a1b2c3d", tokenHash: "h", window: nil, label: "p", control: false, created: now, expires: now.addingTimeInterval(3600))
    var g = GuestRoomGate()
    check("room gate: never shared, the room is open", !g.closed(live: [], now: now))
    check("room gate: closed while a link is live", g.closed(live: [link], now: now))
    check("room gate: still closed right after the link is revoked, while a saved guest token could rejoin", g.closed(live: [], now: now.addingTimeInterval(10)))
    var r = GuestRoomGate()
    _ = r.closed(live: [link], now: now)
    r.linkEnded(now: now.addingTimeInterval(60))
    check("room gate: a revoke keeps it closed for the token lifetime plus a minute", r.closed(live: [], now: now.addingTimeInterval(60 + 600 + 59)))
    check("room gate: closed until the link's expiry plus the margin", r.closed(live: [], now: now.addingTimeInterval(3600 + 600 + 59)))
    check("room gate: open again after that", !r.closed(live: [], now: now.addingTimeInterval(3600 + 660 + 1)))
    let restored = GuestRoomGate.restored(fileChanged: now)
    var copy = restored
    check("room gate: after a host restart it stays closed if links changed in the last 11 minutes", copy.closed(live: [], now: now.addingTimeInterval(300)))
    check("room gate: and opens later", !copy.closed(live: [], now: now.addingTimeInterval(700)))
    var none = GuestRoomGate.restored(fileChanged: nil)
    check("room gate: no share-links file means open", !none.closed(live: [], now: now))
    expect("room gate: the next expiry is when to update permissions", GuestRoomGate.nextExpiry([link], now: now), 3600)
    expect("room gate: no live links, no timer", GuestRoomGate.nextExpiry([], now: now), nil)

    let mac = TrackGrantPlan.Participant(sid: "PA_mac", identity: "view-Air-abc.0123456789abcdef")
    let back = TrackGrantPlan.Participant(sid: "PA_g", identity: "guest-0a1b2c3d-aaaaaa")
    let plan = TrackGrantPlan.make(participants: [mac, back], tracks: [.init(sid: "TR_1", name: "win-1")], link: { _ in nil }, parent: { _ in nil },
                                   sharedParents: [1], closed: false)
    check("room gate: a revoked guest rejoining with a saved token closes the room before it is kicked",
          !plan.allParticipantsAllowed && plan.grants.first { $0.participantSid == "PA_g" }?.trackSids == [])
    check("room gate: owners keep every track meanwhile", plan.grants.first { $0.participantSid == "PA_mac" }?.allTracks == true)
}

private func askThrottleTests() {
    let now = Date(timeIntervalSince1970: 500)
    var t = AskThrottle()
    check("ask panels: the first ask on a link opens a panel", t.mayShowPanel(link: "L1", now: now))
    check("ask panels: one open panel per link", !t.mayShowPanel(link: "L1", now: now.addingTimeInterval(1)))
    check("ask panels: another link gets its own", t.mayShowPanel(link: "L2", now: now))
    t.panelClosed(link: "L1", now: now.addingTimeInterval(5))
    check("ask panels: a cooldown after the panel closes", !t.mayShowPanel(link: "L1", now: now.addingTimeInterval(20)))
    check("ask panels: after 30 s a new panel may open", t.mayShowPanel(link: "L1", now: now.addingTimeInterval(36)))
}

private func injectedClickTests() {
    let panel = guardedPanelRect(CGRect(x: 100, y: 700, width: 380, height: 160), primaryHeight: 1000)
    expect("guarded panels: frames turn into global top-left coordinates", panel, CGRect(x: 100, y: 140, width: 380, height: 160))
    check("guarded panels: an injected click on a guest Ask panel is blocked", WholeMac.blocksInjectedClick(at: CGPoint(x: 300, y: 200), guarded: [panel]))
    check("guarded panels: clicks elsewhere go through", !WholeMac.blocksInjectedClick(at: CGPoint(x: 50, y: 50), guarded: [panel]))
    let tagged = PortholeEventTag.source().flatMap { CGEvent(mouseEventSource: $0, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: 300, y: 200), mouseButton: .left) }
    check("guarded panels: a click the host injected carries the tag the panels ignore", PortholeEventTag.isInjected(tagged))
    check("guarded panels: a person's click does not", !PortholeEventTag.isInjected(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)))
    let cmd: Modifiers = [.command], ctrl: Modifiers = [.control]
    let blocked: [(String, UInt16, Modifiers)] = [
        ("Spotlight", 49, cmd), ("Finder search", 49, [.command, .option]), ("input source", 49, ctrl), ("app switcher", 48, cmd),
        ("force quit", 53, [.command, .option]), ("Mission Control", 126, ctrl), ("a space", 124, ctrl), ("desktop 2", 19, ctrl),
        ("screenshot", 21, [.command, .shift]), ("lock screen", 12, [.command, .control]), ("log out", 12, [.command, .shift]),
        ("menu bar focus", 120, ctrl), ("the Dock", 2, [.command, .option]), ("the Mission Control key", 160, []), ("show desktop", 103, []),
        ("the Spotlight key", 129, []), ("special key 176", 176, []), ("special key 177", 177, []), ("special key 178", 178, []), ("the Globe key", 179, []),
        ("the Fn key", 63, []), ("the power key", 127, []), ("the brightness up key", 144, []), ("the brightness down key", 145, []),
    ]
    for (name, code, mods) in blocked { check("guest keys: \(name) is a system shortcut", isShortcut(code, mods)) }
    let allowed: [(String, UInt16, Modifiers)] = [
        ("a letter", 0, []), ("space", 49, []), ("shift-space", 49, [.shift]), ("tab", 48, []), ("copy", 8, cmd), ("save", 1, cmd),
        ("an arrow", 124, []), ("word left", 123, [.option]), ("line start", 123, cmd), ("escape", 53, []), ("quit the app", 12, cmd), ("a digit", 19, []),
    ]
    for (name, code, mods) in allowed { check("guest keys: \(name) is typed", !isShortcut(code, mods)) }
    guestLayoutTests()
    func mayType(front: Int32? = 7, focused: UInt32? = 40, element: Int32? = 7, family: [UInt32: Int32] = [:]) -> Bool {
        GuestKeys.mayType(frontmostPID: front, focusedWindow: focused, focusedElementPID: element, window: 40, owner: 7, family: family)
    }
    check("guest typing: the shared window has the keyboard", mayType())
    check("guest typing: another app is in front", !mayType(front: 9, element: 9))
    check("guest typing: another window of the app has the keyboard", !mayType(focused: 41))
    check("guest typing: Spotlight or another panel holds the text focus", !mayType(element: 300))
    check("guest typing: an app without a readable focused element still types", mayType(element: nil))
    check("guest typing: an unreadable focused window is refused", !mayType(focused: nil))
    check("guest typing: the window's own sheet or dialog has the keyboard", mayType(focused: 41, family: [41: 7]))
    check("guest typing: another window does while the sheet is open", !mayType(focused: 42, family: [41: 7]))
    check("guest typing: its own panel, which a system service draws", mayType(focused: 40, element: 555, family: [50: 555]) && mayType(focused: 50, element: 555, family: [50: 555]))
    check("guest typing: another service holds the text focus", !mayType(focused: 40, element: 556, family: [50: 555]))
    check("guest typing: in an open or save panel, whose fields belong to the panel service",
          GuestKeys.mayType(frontmostPID: 7, focusedWindow: 41, focusedElementPID: 555, inPanelService: true, window: 40, owner: 7, family: [41: 7]))
    check("guest typing: not when that panel isn't the window's own",
          !GuestKeys.mayType(frontmostPID: 7, focusedWindow: 41, focusedElementPID: 555, inPanelService: true, window: 40, owner: 7, family: [:]))
    var presses = GuestPresses()
    check("guest typing: before any click", presses.mayType("g"))
    presses.pressed("g", landed: false)
    check("guest typing: not after a click that didn't land, another guest still may", !presses.mayType("g") && presses.mayType("h"))
    presses.pressed("g", landed: true)
    check("guest typing: again once a click lands", presses.mayType("g"))
    presses.pressed("g", landed: false)
    presses.left("g")
    expect("guest typing: a guest who left is forgotten", presses, GuestPresses())
    check("guest typing: a sheet doesn't count while another app is in front", !mayType(front: 9, focused: 41, family: [41: 7]))
}

private func isShortcut(_ code: UInt16, _ mods: Modifiers, _ character: String? = nil, _ shifted: String? = nil) -> Bool {
    GuestKeys.isSystemShortcut(code: code, character: character, shifted: shifted, mods: mods)
}

private func guestLayoutTests() {
    let cmd: Modifiers = [.command]
    let blocked: [(String, UInt16, String?, String?, Modifiers)] = [
        ("the Help menu", 44, "/", "?", [.command, .shift]), ("the Help menu on an unreadable layout", 44, nil, nil, [.command, .shift]),
        ("the Help menu where ? is on another key", 27, "ß", "?", [.command, .shift]), ("the Help menu where / is on another key", 26, "/", "|", [.command, .shift]),
        ("the Help menu where / needs Shift", 47, ":", "/", [.command, .shift]),
        ("the next window", 50, "`", "~", cmd), ("the window before", 50, "`", "~", [.command, .shift]), ("the next window on a layout with < there", 50, "<", ">", cmd),
        ("the next window on the extra key of European keyboards", 10, "§", "±", cmd), ("the next window where ` is on another key", 42, "`", "£", cmd),
        ("the window before where ` needs Shift", 33, "@", "`", [.command, .shift]), ("the next window with Option", 50, "`", "~", [.command, .option]),
        ("log out on AZERTY", 0, "q", "Q", [.command, .shift]), ("log out at once on AZERTY", 0, "q", "Q", [.command, .option, .shift]),
        ("lock screen on AZERTY", 0, "q", "Q", [.command, .control]), ("lock screen with Caps Lock", 0, "Q", "Q", [.command, .control]),
        ("log out by the key where Q usually is", 12, "a", "A", [.command, .shift]), ("the Dock on Dvorak", 4, "d", "D", [.command, .option]),
    ]
    for (name, code, character, shifted, mods) in blocked { check("guest keys: \(name) is a system shortcut", isShortcut(code, mods, character, shifted)) }
    let allowed: [(String, UInt16, String?, String?, Modifiers)] = [
        ("a question mark", 44, "/", "?", [.shift]), ("a slash", 44, "/", "?", []), ("⌘/", 44, "/", "?", cmd), ("a backtick", 50, "`", "~", []), ("a tilde", 50, "`", "~", [.shift]),
        ("a letter q", 12, "q", "Q", []), ("a capital Q", 12, "q", "Q", [.shift]), ("select all on AZERTY", 12, "a", "A", cmd), ("quit the app on AZERTY", 0, "q", "Q", cmd),
        ("⌘⇧A", 0, "a", "A", [.command, .shift]), ("⌘⇧[", 33, "[", "{", [.command, .shift]), ("⌘⇧Z", 6, "z", "Z", [.command, .shift]), ("⌘D", 2, "d", "D", cmd),
        ("⌘⌥F", 3, "f", "F", [.command, .option]), ("⌘,", 43, ",", "<", cmd), ("⌘\\", 42, "\\", "|", cmd), ("Command alone", 55, nil, nil, cmd), ("Shift alone", 56, nil, nil, [.shift]),
    ]
    for (name, code, character, shifted, mods) in allowed { check("guest keys: \(name) is typed", !isShortcut(code, mods, character, shifted)) }
    check("guest keys: modifier keys have no character", Modifiers.flagKeyCodes.allSatisfy { GuestKeys.character(for: $0) == nil && GuestKeys.character(for: $0, with: .shift) == nil })
}

private func guestPointerTests() {
    let p = CGPoint(x: 500, y: 300)
    let shared = WindowSnapshot(id: 10, pid: 100, owner: "Scratch", layer: 0, bounds: CGRect(x: 200, y: 100, width: 800, height: 600))
    func over(_ id: UInt32, pid: Int32, owner: String, layer: Int = 0, bounds: CGRect = CGRect(x: 400, y: 200, width: 300, height: 200)) -> WindowSnapshot {
        WindowSnapshot(id: id, pid: pid, owner: owner, layer: layer, bounds: bounds)
    }
    func target(_ windows: [WindowSnapshot], hit: UInt32? = nil, at point: CGPoint = p, companions: Set<UInt32> = [], opener: UInt32? = nil) -> GuestPointer.Target {
        let top = hit.map { id in windows.first { $0.id == id } } ?? windows.first { $0.bounds.contains(point) }
        return GuestPointer.target(at: point, on: top, window: 10, companions: companions, opener: { _ in opener })
    }
    expect("guest pointer: the shared window on top", target([shared]), .window)
    expect("guest pointer: the shared window with another app beside it", target([over(20, pid: 200, owner: "Mail", bounds: CGRect(x: 700, y: 100, width: 300, height: 600)), shared]), .window)
    expect("guest pointer: covered by another app", target([over(20, pid: 200, owner: "Mail"), shared]), .elsewhere)
    expect("guest pointer: an app behind the shared window doesn't matter", target([shared, over(20, pid: 200, owner: "Mail")]), .window)
    expect("guest pointer: covered by another app's floating panel", target([over(20, pid: 200, owner: "Notes", layer: 3), shared]), .elsewhere)
    expect("guest pointer: covered by a notification", target([over(20, pid: 201, owner: "Notification Center", layer: 21), shared]), .elsewhere)
    expect("guest pointer: covered by the menu bar", target([over(20, pid: 1, owner: "Window Server", layer: 24), shared]), .elsewhere)
    expect("guest pointer: covered by another window of the same app", target([over(11, pid: 100, owner: "Scratch"), shared]), .elsewhere)
    expect("guest pointer: or by its floating panel that is no companion", target([over(11, pid: 100, owner: "Scratch", layer: 3), shared]), .elsewhere)
    expect("guest pointer: on its own sheet or dialog", target([over(11, pid: 100, owner: "Scratch"), shared], companions: [11]), .companion)
    expect("guest pointer: on its open panel, which a system service owns",
           target([over(12, pid: 555, owner: "Open and Save Panel Service (Scratch)"), shared], companions: [12]), .companion)
    expect("guest pointer: on an open panel of someone else", target([over(12, pid: 555, owner: "Open and Save Panel Service (Mail)"), shared]), .elsewhere)
    let menu = over(13, pid: 100, owner: "Scratch", layer: GuestPointer.menuLayer)
    expect("guest pointer: on a menu opened in the shared window", target([menu, shared], opener: 10), .companion)
    expect("guest pointer: on a menu opened in its sheet", target([menu, shared], companions: [11], opener: 11), .companion)
    expect("guest pointer: on a menu opened in another window of the app", target([menu, shared], opener: 20), .elsewhere)
    expect("guest pointer: on a menu of the app that nothing shows to be the window's, such as one from the menu bar", target([menu, shared]), .elsewhere)
    expect("guest pointer: on another app's menu", target([over(13, pid: 200, owner: "Mail", layer: GuestPointer.menuLayer), shared]), .elsewhere)
    let panelMenu = over(14, pid: 555, owner: "Open and Save Panel Service", layer: GuestPointer.menuLayer)
    expect("guest pointer: on a menu of its open panel", target([panelMenu, shared], companions: [12], opener: 12), .companion)
    expect("guest pointer: on a menu of someone else's", target([panelMenu, shared], opener: 12), .elsewhere)
    expect("guest pointer: another app over the window's own sheet", target([over(20, pid: 200, owner: "Mail"), over(11, pid: 100, owner: "Scratch"), shared], companions: [11]), .elsewhere)
    expect("guest pointer: nothing there", target([], hit: 0), .elsewhere)
    expect("guest pointer: the desktop", target([shared], hit: 0, at: CGPoint(x: 5, y: 5)), .elsewhere)
    let dragImage = over(30, pid: 100, owner: "Scratch", layer: 500)
    expect("guest pointer: a drag image lets the pointer through to the window", target([dragImage, shared], hit: 10), .window)
    expect("guest pointer: or to whatever else is under it", target([dragImage, over(20, pid: 200, owner: "Mail"), shared], hit: 20), .elsewhere)
    expect("guest pointer: a window that moved away since the hit test", target([shared], hit: 10, at: CGPoint(x: 5, y: 5)), .elsewhere)
    expect("guest pointer: a window that vanished since the hit test", target([shared], hit: 77), .elsewhere)

    let edge = GuestPointer.inside(CGPoint(x: 1000, y: 700), shared.bounds)
    check("guest pointer: the far edge is moved just inside the window", shared.bounds.contains(edge) && edge.x > 998 && edge.y > 698)
    expect("guest pointer: other points stay", GuestPointer.inside(p, shared.bounds), p)

    let last = CGPoint(x: 450, y: 250)
    expect("guest pointer: an allowed press lands", GuestPointer.point(.down, at: p, allowed: true, last: nil), p)
    expect("guest pointer: a press elsewhere is dropped", GuestPointer.point(.down, at: p, allowed: false, last: nil), nil)
    expect("guest pointer: hovering elsewhere is dropped", GuestPointer.point(.move, at: p, allowed: false, last: nil), nil)
    expect("guest pointer: hovering over the window moves the pointer", GuestPointer.point(.move, at: p, allowed: true, last: nil), p)
    expect("guest pointer: a drag goes on where it is allowed", GuestPointer.point(.drag, at: p, allowed: true, last: last), p)
    expect("guest pointer: a drag point elsewhere is skipped", GuestPointer.point(.drag, at: p, allowed: false, last: last), nil)
    expect("guest pointer: a drag whose press was dropped does nothing", GuestPointer.point(.drag, at: p, allowed: true, last: nil), nil)
    expect("guest pointer: a release lands where it is allowed", GuestPointer.point(.up, at: p, allowed: true, last: last), p)
    expect("guest pointer: a release elsewhere lands at the last allowed point", GuestPointer.point(.up, at: p, allowed: false, last: last), last)
    expect("guest pointer: a release whose press was dropped does nothing", GuestPointer.point(.up, at: p, allowed: true, last: nil), nil)
}

private func guestPaceTests() {
    var pace = GuestPace()
    check("guest pace: a first click may raise the window", pace.mayWork(now: 100))
    pace.worked(from: 100, to: 100.1)
    check("guest pace: another click right after may not", !pace.mayWork(now: 100.2))
    check("guest pace: it rests ten times as long as the raise took", !pace.mayWork(now: 101.09) && pace.mayWork(now: 101.11))
    pace.worked(from: 200, to: 200.001)
    check("guest pace: a quick raise hardly rests", pace.mayWork(now: 200.02))
    var apps = SlowApps()
    apps.asked(7, from: 100, to: 100.2)
    check("slow apps: one that answers in time is asked again at once", apps.mayAsk(7, now: 100.2))
    apps.asked(7, from: 199, to: 199.5)
    check("slow apps: one slow answer is forgiven", apps.mayAsk(7, now: 199.5))
    apps.asked(7, from: 200, to: 200.5)
    check("slow apps: one that is slow twice in a row is left alone for ten times as long", !apps.mayAsk(7, now: 205.4) && apps.mayAsk(7, now: 205.6))
    check("slow apps: other apps are still asked", apps.mayAsk(8, now: 201))
    apps.asked(7, from: 206, to: 206.5)
    check("slow apps: one that is still slow after the pause is left alone again", !apps.mayAsk(7, now: 207))
    apps.asked(7, from: 212, to: 212.01)
    expect("slow apps: an app that answers in time is forgotten", apps, SlowApps())
}

private func guestModifierTests() {
    let cmd: UInt16 = 55, shift: UInt16 = 56
    var held = HeldInput()
    expect("guest modifiers: a press carries what the guest says", held.modifierFlags(code: cmd, down: true, asked: [.command], by: "g"), [.command])
    expect("guest modifiers: a release with nothing else held carries none, whatever it says",
           held.modifierFlags(code: cmd, down: false, asked: [.command, .option], by: "g"), [])
    held.press(.key(cmd), by: "g", window: 1, mods: [.command])
    held.press(.key(shift), by: "g", window: 1, mods: [.command, .shift])
    expect("guest modifiers: releasing one of two keeps the other", held.modifierFlags(code: cmd, down: false, asked: [.shift], by: "g"), [.shift])
    expect("guest modifiers: a release can't add one that was never pressed", held.modifierFlags(code: cmd, down: false, asked: [.shift, .control], by: "g"), [.shift])
    held.release(.key(cmd), by: "g")
    expect("guest modifiers: the last release carries none", held.modifierFlags(code: shift, down: false, asked: [.shift], by: "g"), [])
}

private func guestPasteTests() {
    let v: UInt16 = 9, insert: UInt16 = 114
    let pastes: [(String, UInt16, String?, Modifiers)] = [
        ("⌘V", v, "v", [.command]), ("⌘⇧V", v, "V", [.command, .shift]), ("⌘⌥⇧V", v, "v", [.command, .option, .shift]), ("⌘⌃V", v, "v", [.command, .control]),
        ("⌃V", v, "v", [.control]), ("⇧Insert", insert, nil, [.shift]), ("⌘V where V sits on another key", 47, "v", [.command]), ("⌘V on an unreadable layout", v, nil, [.command]),
    ]
    for (name, code, character, mods) in pastes { check("guest paste: \(name) pastes", GuestKeys.isPaste(code: code, character: character, mods: mods)) }
    let others: [(String, UInt16, String?, Modifiers)] = [
        ("a typed v", v, "v", []), ("a capital V", v, "V", [.shift]), ("⌥V", v, "v", [.option]), ("⌘C", 8, "c", [.command]), ("Insert alone", insert, nil, []),
    ]
    for (name, code, character, mods) in others { check("guest paste: \(name) doesn't", !GuestKeys.isPaste(code: code, character: character, mods: mods)) }
    check("guest paste: some key types c with Command on this Mac's layout", (0..<50).contains { GuestKeys.character(for: $0)?.lowercased() == "c" })

    var clip = GuestClipboard()
    check("guest clipboard: what the host copied can't be pasted by a guest", !clip.mayPaste("guest-a", changeCount: 5))
    clip.received(from: "guest-a", changeCount: 6)
    check("guest clipboard: a guest may paste its own text", clip.mayPaste("guest-a", changeCount: 6))
    check("guest clipboard: and again", clip.mayPaste("guest-a", changeCount: 6))
    check("guest clipboard: another guest may not", !clip.mayPaste("guest-b", changeCount: 6))
    check("guest clipboard: nor the same guest once the host copied something", !clip.mayPaste("guest-a", changeCount: 7))
    clip.received(from: "guest-a", changeCount: 8)
    check("guest clipboard: until it sends its text again", clip.mayPaste("guest-a", changeCount: 8))
    clip.received(from: "guest-b", changeCount: 9)
    check("guest clipboard: the last guest to send text is the one who may paste", clip.mayPaste("guest-b", changeCount: 9) && !clip.mayPaste("guest-a", changeCount: 9))
}

private func guestRequestLimitTests() {
    let g = "guest-0a1b2c3d-aaaaaa", other = "guest-ffffffff-aaaaaa"
    func viewer(_ i: Int) -> String { "guest-0a1b2c3d-viewer\(i)" }
    var page = GuestRequestLimit()
    check("guest requests: twenty viewers of one link who open it at the same time are all answered",
          (0..<20).allSatisfy { page.allows(.list, from: viewer($0), now: 100) && page.allows(.open, from: viewer($0), now: 100) })
    var retry = GuestRequestLimit()
    check("guest requests: every try of four pages' own retries gets through",
          (0..<40).allSatisfy { retry.allows(.open, from: viewer($0 % 4), now: 200 + Double($0 / 4)) })

    func served(_ kind: Message.Kind, perSecond: Int, seconds: Int, clients: Int = 1, release: Bool = false) -> Int {
        var limit = GuestRequestLimit()
        return (0..<(perSecond * seconds)).filter { limit.allows(kind, from: viewer($0 % clients), now: 500 + Double($0) / Double(perSecond), release: release) }.count
    }
    for kind in [Message.Kind.list, .open, .ask, .thumb, .resize] {
        let one = served(kind, perSecond: 1000, seconds: 10), many = served(kind, perSecond: 1000, seconds: 10, clients: 1000)
        check("guest flood: \(kind.rawValue) is answered about five times a second for a link", (65...72).contains(one))
        expect("guest flood: and no more often with a thousand client names", many, one)
    }
    for kind in [Message.Kind.key, .mouse, .close] {
        check("guest requests: \(kind.rawValue) has no wait of its own", page.allows(kind, from: g, now: 320) && page.allows(kind, from: g, now: 320))
    }
    expect("guest flood: the 60 moves a second of eight viewers all get through", served(.mouse, perSecond: 480, seconds: 60, clients: 8), 28_800)
    expect("guest flood: moves, scrolling and typing of one together too", served(.mouse, perSecond: 290, seconds: 60), 17_400)
    let moves = served(.mouse, perSecond: 5000, seconds: 10)
    check("guest flood: 5000 a second are cut to about 600 a second", (7100...7300).contains(moves))
    expect("guest flood: with many client names too", served(.mouse, perSecond: 5000, seconds: 10, clients: 1000), moves)
    expect("guest flood: letting go of what is held always gets through", served(.mouse, perSecond: 5000, seconds: 2, release: true), 10_000)
    let icons = served(.icon, perSecond: 1000, seconds: 10, clients: 50)
    check("guest flood: icons are cut to about twenty a second", (430...445).contains(icons))
    var lists = GuestRequestLimit()
    check("guest flood: the 24 icons a page asks for after its list are sent to ten viewers at once", (0..<10).allSatisfy { v in
        (0..<24).allSatisfy { _ in lists.allows(.icon, from: viewer(v), now: 600) }
    })
    var busy = GuestRequestLimit()
    for _ in 0..<3000 { _ = busy.allows(.mouse, from: g, now: 700) }
    check("guest flood: guests of another link aren't held up", !busy.allows(.mouse, from: g, now: 700) && busy.allows(.mouse, from: other, now: 700))
    check("guest flood: it ends when the flood does", busy.allows(.mouse, from: g, now: 701))
    guestSizeTests()
    var lines = 0
    for i in 0..<10_000 where busy.mayLog(viewer(i), now: 800 + Double(i) / 1000) { lines += 1 }
    check("guest flood: refusals fill the log with about a line a second for a link", (28...31).contains(lines))
}

private func guestSizeTests() {
    let g = "guest-0a1b2c3d-aaaaaa", same = "guest-0a1b2c3d-bbbbbb", other = "guest-ffffffff-aaaaaa"
    var typing = GuestRequestLimit()
    check("guest text: five guests of a link who hold a key down all get through", (0..<9000).allSatisfy {
        typing.allows(.text, from: "guest-0a1b2c3d-\($0 % 5)", now: 100 + Double($0) / 150, units: 1)
    })
    var text = GuestRequestLimit()
    check("guest text: a message of 1000 units is typed", text.allows(.text, from: g, now: 100, units: 1000))
    check("guest text: a longer one never is", !text.allows(.text, from: g, now: 200, units: 1001))
    check("guest text: and costs nothing", text.allows(.text, from: g, now: 200, units: 1000))
    check("guest text: then the link's guests wait", !text.allows(.text, from: same, now: 200, units: 1) && text.allows(.text, from: other, now: 200, units: 1))
    check("guest text: 200 units a second come back", !text.allows(.text, from: g, now: 201, units: 201) && text.allows(.text, from: g, now: 201, units: 200))
    check("guest text: the size of other messages doesn't count", text.allows(.key, from: g, now: 201, units: 5000))

    var clip = GuestRequestLimit()
    check("guest clipboard limit: 20 pastes in a row are read", (0..<20).allSatisfy { _ in
        defer { clip.clipboardRead(from: g) }
        return clip.mayReadClipboard(from: g, now: 300)
    })
    check("guest clipboard limit: then the link's guests wait", !clip.mayReadClipboard(from: g, now: 300) && !clip.mayReadClipboard(from: same, now: 300))
    check("guest clipboard limit: another link doesn't", clip.mayReadClipboard(from: other, now: 300))
    check("guest clipboard limit: two a second come back", (0..<3).filter { _ in clip.mayReadClipboard(from: g, now: 301) }.count == 2)
    var open = GuestRequestLimit()
    check("guest clipboard limit: four texts of a guest may arrive at once", (0..<4).allSatisfy { _ in open.mayReadClipboard(from: g, now: 400) } && !open.mayReadClipboard(from: g, now: 500))
    check("guest clipboard limit: another guest of the link may still send", open.mayReadClipboard(from: same, now: 500))
    open.clipboardRead(from: g)
    check("guest clipboard limit: one that has arrived makes room for the next", open.mayReadClipboard(from: g, now: 600) && !open.mayReadClipboard(from: g, now: 700))
    open.left(g)
    open.clipboardRead(from: g)
    check("guest clipboard limit: a guest who left is forgotten", (0..<4).allSatisfy { _ in open.mayReadClipboard(from: g, now: 800) } && !open.mayReadClipboard(from: g, now: 900))
}

private func guestMenuTests() {
    func window(_ id: UInt32, pid: Int32 = 100, layer: Int = 0, size: CGFloat = 200) -> WindowSnapshot {
        WindowSnapshot(id: id, pid: pid, owner: "App", layer: layer, bounds: CGRect(x: 50, y: 50, width: size, height: size))
    }
    func menu(_ id: UInt32, pid: Int32 = 100, size: CGFloat = 200) -> WindowSnapshot { window(id, pid: pid, layer: GuestPointer.menuLayer, size: size) }
    func foreign(_ windows: [WindowSnapshot], parents: [UInt32: UInt32] = [:], hidden: [WindowSnapshot] = []) -> Bool {
        let tree = WindowTree(onScreen: windows, parents: { ids in parents.filter { ids.contains($0.key) } }, lookup: { id in hidden.first { $0.id == id } })
        return GuestKeys.foreignMenu(in: tree, window: 10, family: [11])
    }
    check("guest menus: no menu is open", !foreign([window(10), window(11), window(20, pid: 200)]) && !foreign([]))
    check("guest menus: the shared window's right-click menu takes a guest's keys", !foreign([menu(30), window(10)], parents: [30: 10]))
    check("guest menus: also when only the menus were listed", !foreign([menu(30)], parents: [30: 10], hidden: [window(10)]))
    check("guest menus: and a submenu of it", !foreign([menu(31), menu(30), window(10)], parents: [31: 30, 30: 10]))
    check("guest menus: and a pop-up button's menu in its dialog", !foreign([menu(30), window(11), window(10)], parents: [30: 11]))
    check("guest menus: a menu from the menu bar doesn't", foreign([menu(30), window(10)]))
    check("guest menus: nor a submenu of it", foreign([menu(31), menu(30), window(10)], parents: [31: 30]))
    check("guest menus: nor a menu of another window of the app", foreign([menu(30), window(20), window(10)], parents: [30: 20]))
    check("guest menus: nor another app's", foreign([menu(30, pid: 200), window(20, pid: 200), window(10)], parents: [30: 20]) && foreign([menu(30, pid: 200), window(10)]))
    check("guest menus: a foreign menu counts while the window's own is open too", foreign([menu(30), menu(40, pid: 200), window(10)], parents: [30: 10]))
    check("guest menus: a tiny window at that height isn't a menu", !foreign([menu(30, pid: 200, size: 23), window(10)]) && foreign([menu(30, pid: 200, size: 24), window(10)]))
    check("guest menus: nor is a window at another height", !foreign([window(30, pid: 200, layer: 25), window(31, pid: 200, layer: 3), window(10)]))
}

private func menuOwnerTests() {
    let layer = GuestPointer.menuLayer
    let place = CGRect(x: 500, y: 300, width: 220, height: 400)
    let menu = WindowSnapshot(id: 30, pid: 100, owner: "TextEdit", layer: layer, bounds: place)
    let known = [WindowSnapshot(id: 10, pid: 100, owner: "TextEdit", layer: 0, bounds: CGRect(x: 200, y: 100, width: 800, height: 600)),
                 WindowSnapshot(id: 20, pid: 200, owner: "Mail", layer: 0, bounds: .zero), menu]
    func owner(_ path: [MenuStep]) -> UInt32? { MenuOwner.window(of: menu, path: path, lookup: { id in known.first { $0.id == id } }) }
    let item = MenuStep(role: "AXMenuItem"), list = MenuStep(role: "AXMenu", bounds: place)
    let text = MenuStep(role: "AXTextArea"), shared = MenuStep(role: "AXWindow", window: 10)
    expect("menu owner: a right-click menu is its window's", owner([item, list, text, shared]), 10)
    expect("menu owner: also when the answer starts at the menu itself", owner([list, text, shared]), 10)
    expect("menu owner: a submenu is the window of the menu it came from",
           owner([item, list, item, MenuStep(role: "AXMenu", bounds: CGRect(x: 280, y: 300, width: 220, height: 500)), text, shared]), 10)
    expect("menu owner: a pop-up button's menu too", owner([item, list, MenuStep(role: "AXPopUpButton"), shared]), 10)
    expect("menu owner: a menu in a sheet is the sheet's", owner([item, list, text, MenuStep(role: "AXSheet", window: 10)]), 10)
    expect("menu owner: a menu from the menu bar has none",
           owner([item, list, MenuStep(role: "AXMenuBarItem"), MenuStep(role: "AXMenuBar"), MenuStep(role: "AXApplication")]), nil)
    expect("menu owner: not even if the menu bar claims to be in a window", owner([item, list, MenuStep(role: "AXMenuBarItem"), MenuStep(role: "AXMenuBar"), shared]), nil)
    expect("menu owner: a menu that leads only to the app has none", owner([item, list, MenuStep(role: "AXApplication")]), nil)
    expect("menu owner: nor one that leads nowhere", owner([item, list]), nil)
    expect("menu owner: no answer means none", owner([]), nil)
    expect("menu owner: an answer about the window underneath isn't one about the menu", owner([text, shared]), nil)
    expect("menu owner: nor one about a menu in another place, such as one drawn by a web page",
           owner([item, MenuStep(role: "AXMenu", bounds: CGRect(x: 500, y: 300, width: 220, height: 380)), text, shared]), nil)
    expect("menu owner: nor one that doesn't say where the menu is", owner([item, MenuStep(role: "AXMenu"), text, shared]), nil)
    expect("menu owner: a step without a role ends it", owner([item, list, MenuStep(role: nil), shared]), nil)
    expect("menu owner: a window without a number is none", owner([item, list, text, MenuStep(role: "AXWindow")]), nil)
    expect("menu owner: nor is one that has closed", owner([item, list, text, MenuStep(role: "AXWindow", window: 99)]), nil)
    expect("menu owner: nor another app's window", owner([item, list, text, MenuStep(role: "AXWindow", window: 20)]), nil)
    expect("menu owner: nor the menu itself", owner([item, list, text, MenuStep(role: "AXWindow", window: 30)]), nil)
}

private func looseMenuTests() {
    let layer = GuestPointer.menuLayer
    func window(_ id: UInt32, layer: Int = 0) -> WindowSnapshot { WindowSnapshot(id: id, pid: 100, owner: "App", layer: layer, bounds: CGRect(x: 50, y: 50, width: 200, height: 200)) }
    func tree(_ windows: [WindowSnapshot], parents: [UInt32: UInt32] = [:], owners: [UInt32: UInt32]) -> WindowTree {
        var t = WindowTree(onScreen: windows, parents: { ids in parents.filter { ids.contains($0.key) } }, lookup: { _ in nil })
        t.nameOwners { owners[$0.id] }
        return t
    }
    func foreign(_ t: WindowTree) -> Bool { GuestKeys.foreignMenu(in: t, window: 10, family: [11]) }
    let one = [window(30, layer: layer), window(10)], two = [window(31, layer: layer)] + one
    check("guest menus: a loose menu that is shown to be the window's takes a guest's keys", !foreign(tree(one, owners: [30: 10])))
    check("guest menus: and one of its dialog's", !foreign(tree(one, owners: [30: 11])))
    check("guest menus: and its submenu, loose or hanging from it", !foreign(tree(two, owners: [30: 10, 31: 10])) && !foreign(tree(two, parents: [31: 30], owners: [30: 10])))
    check("guest menus: not one of another window of the app", foreign(tree(one, owners: [30: 20])))
    check("guest menus: nor when a second loose menu gets no answer", foreign(tree(two, owners: [30: 10])))
    expect("separate menus: those that hang from nothing, with their owner", tree(two, parents: [31: 30], owners: [30: 10]).separateMenus, [30: 10, 31: 10])
    expect("separate menus: not one that hangs from its window, which is in the window's picture", tree(one, parents: [30: 10], owners: [:]).separateMenus, [:])
    expect("separate menus: nor one without an owner", tree(one, owners: [:]).separateMenus, [:])
    var asked: [UInt32] = []
    var hanging = WindowTree(onScreen: two, parents: { ids in [31: 30, 30: 10].filter { ids.contains($0.key) } }, lookup: { _ in nil })
    hanging.nameOwners { asked.append($0.id); return 20 }
    check("separate menus: the app isn't asked about a menu that hangs from a window", asked.isEmpty && hanging.opener(of: 31) == 10)
}

private func menuOwnersTests() {
    let menu = WindowSnapshot(id: 30, pid: 100, owner: "TextEdit", layer: GuestPointer.menuLayer, bounds: CGRect(x: 0, y: 0, width: 200, height: 300))
    var owners = MenuOwners()
    var clock = 10.0, asked = 0
    func ask(_ m: WindowSnapshot, takes: Double, answer: UInt32?) -> UInt32? {
        owners.owner(of: m, now: { clock }) { asked += 1; clock += takes; return answer }
    }
    expect("menu owners: the app is asked", ask(menu, takes: 0.01, answer: 10), 10)
    clock += 0.05
    check("menu owners: and its answer kept for ten times as long as it took", ask(menu, takes: 0.01, answer: 20) == 10 && asked == 1)
    clock += 0.06
    check("menu owners: then it is asked again", ask(menu, takes: 0.01, answer: 20) == 20 && asked == 2)
    clock += 0.2
    _ = ask(menu, takes: 0.1, answer: 10)
    clock += 0.9
    check("menu owners: a slow answer counts until the app may be asked again", ask(menu, takes: 0, answer: 20) == 10 && asked == 3)
    owners.keep(onScreen: [menu.id])
    check("menu owners: while the menu is on screen", ask(menu, takes: 0, answer: 20) == 10 && asked == 3)
    owners.keep(onScreen: [])
    check("menu owners: a menu that left the screen is asked about again", ask(menu, takes: 0.1, answer: 20) == 20 && asked == 4)
    clock += 1
    var moved = menu
    moved.bounds.size.height = 200
    expect("menu owners: a menu of another size in the same window is a new one", ask(moved, takes: 0.25, answer: nil), nil)
    clock += 2
    check("menu owners: an app that didn't answer isn't asked again at once, and the menu stays refused", ask(moved, takes: 0, answer: 10) == nil && asked == 5)
}
