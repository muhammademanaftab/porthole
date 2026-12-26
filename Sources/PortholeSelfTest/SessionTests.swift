import CoreGraphics
import Foundation
import PortholeCore

func sessionTests() {
    startGateTests()
    heldInputTests()
    var r = SessionRegistry()
    expect("sessions: first viewer starts the capture", r.beginOpen(1, by: "A"), .start)
    expect("sessions: second viewer during start waits for it", r.beginOpen(1, by: "B"), .waitForStart)
    check("sessions: input is refused while the capture is still starting", !r.acceptsInput(1, from: "A"))
    check("sessions: successful start keeps the session", r.startSucceeded(1))
    check("sessions: both viewers get the opened reply", r.shouldReply(1, to: "A") && r.shouldReply(1, to: "B"))
    expect("sessions: third viewer joins the live session", r.beginOpen(1, by: "C"), .alreadyLive)
    expect("sessions: one live session", r.openCount, 1)
    check("sessions: input accepted from a viewer with the window open", r.acceptsInput(1, from: "A"))
    check("sessions: input refused from someone who never opened it", !r.acceptsInput(1, from: "Z"))
    check("sessions: input refused for a window that is not open", !r.acceptsInput(2, from: "A"))

    check("sessions: release by one of several viewers keeps the session", !r.release(1, by: "A"))
    check("sessions: released viewer's input is refused", !r.acceptsInput(1, from: "A"))
    check("sessions: remaining viewer's input is still accepted", r.acceptsInput(1, from: "B"))
    check("sessions: release by someone who never opened it changes nothing", !r.release(1, by: "Z") && r.acceptsInput(1, from: "B"))
    check("sessions: release by the second-to-last viewer keeps it", !r.release(1, by: "B"))
    check("sessions: release by the last viewer stops the session", r.release(1, by: "C"))
    check("sessions: releasing again does nothing", !r.release(1, by: "C"))
    check("sessions: nothing left after the last release", r.openCount == 0 && r.viewers[1] == nil)

    var c = SessionRegistry()
    _ = c.beginOpen(5, by: "A")
    check("close during start: release before the capture is live stops nothing yet", !c.release(5, by: "A"))
    check("close during start: finishing the start reports it must be stopped", !c.startSucceeded(5))
    check("close during start: no opened reply and no session", !c.shouldReply(5, to: "A") && c.openCount == 0 && c.viewers[5] == nil)
    expect("close during start: a later open starts afresh", c.beginOpen(5, by: "A"), .start)

    var p = SessionRegistry()
    _ = p.beginOpen(6, by: "A"); _ = p.beginOpen(6, by: "B")
    _ = p.release(6, by: "A")
    check("partial close during start: session kept for the remaining viewer", p.startSucceeded(6))
    check("partial close during start: only the remaining viewer gets the reply", !p.shouldReply(6, to: "A") && p.shouldReply(6, to: "B"))

    var f = SessionRegistry()
    _ = f.beginOpen(7, by: "A"); _ = f.beginOpen(7, by: "B")
    f.startFailed(7)
    f.openFailed(7, by: "A"); f.openFailed(7, by: "B")
    check("failed start: viewers are removed and nothing is live", f.openCount == 0 && !f.shouldReply(7, to: "A") && !f.shouldReply(7, to: "B"))
    expect("failed start: the next open tries again", f.beginOpen(7, by: "A"), .start)

    var l = SessionRegistry()
    for id: UInt32 in [1, 2, 3] { _ = l.beginOpen(id, by: "A"); _ = l.startSucceeded(id) }
    _ = l.beginOpen(2, by: "B")
    expect("viewer leaves: every window only they had open is stopped", l.releaseAll(by: "A"), [1, 3])
    check("viewer leaves: shared window stays for the other viewer", l.acceptsInput(2, from: "B") && !l.acceptsInput(2, from: "A"))
    expect("viewer leaves: one session left", l.openCount, 1)

    var w = SessionRegistry()
    _ = w.beginOpen(9, by: "A"); _ = w.beginOpen(9, by: "B"); _ = w.startSucceeded(9)
    expect("window closed on the host: all its viewers are told", w.windowClosed(9), ["A", "B"])
    check("window closed on the host: input refused afterwards", !w.acceptsInput(9, from: "A") && w.openCount == 0)
    expect("window closed on the host: second notice is ignored", w.windowClosed(9), nil)
    var s = SessionRegistry()
    _ = s.beginOpen(4, by: "A")
    expect("window closed while still starting is ignored", s.windowClosed(4), nil)

    var z = SessionRegistry()
    for id: UInt32 in [8, 3] { _ = z.beginOpen(id, by: "A"); _ = z.startSucceeded(id) }
    expect("room rejoin: every live session is stopped", z.reset(), [3, 8])
    check("room rejoin: no viewers or input remain", z.openCount == 0 && z.viewers.isEmpty && !z.acceptsInput(3, from: "A"))
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: [String] = []
    func add(_ s: String) { lock.lock(); value.append(s); lock.unlock() }
    var events: [String] { lock.lock(); defer { lock.unlock() }; return value }
}

private struct Boom: Error, Equatable {}

private func startGateTests() {
    let done = DispatchSemaphore(value: 0)
    var results: [(String, Bool)] = []
    Task.detached {
        let gate = StartGate<UInt32>()
        var out: [(String, Bool)] = []
        do { try await gate.wait(1); out.append(("start gate: waiting with nothing started says still starting", false)) } catch {
            out.append(("start gate: waiting with nothing started says still starting", error is StillStarting))
        }
        let log = Flag()
        let task = gate.begin(1) {
            log.add("work began")
            try await Task.sleep(nanoseconds: 50_000_000)
            log.add("work done")
        }
        out.append(("start gate: the task is registered before its work runs any await", gate.keys == [1]))
        let waiter = Task { try await gate.wait(1); log.add("waiter done") }
        _ = try? await waiter.value
        _ = try? await task.value
        out.append(("start gate: a waiter that arrives at once gets the result only after the start finishes",
                    log.events == ["work began", "work done", "waiter done"]))
        let failing = gate.begin(2) { try await Task.sleep(nanoseconds: 10_000_000); throw Boom() }
        var waiterError: Error?
        do { try await gate.wait(2) } catch { waiterError = error }
        _ = try? await failing.value
        out.append(("start gate: a failed start fails its waiters too", waiterError is Boom))
        gate.finish(1)
        out.append(("start gate: finish forgets the start", gate.keys == [2]))
        do { try await gate.wait(1); out.append(("start gate: after finish a waiter is told it is still starting", false)) } catch {
            out.append(("start gate: after finish a waiter is told it is still starting", error is StillStarting))
        }
        out.append(("start gate: the still-starting message", StillStarting().localizedDescription == "The window is still starting. Try again in a moment."))
        results = out
        done.signal()
    }
    done.wait()
    for (name, ok) in results { check(name, ok) }
}

private func heldInputTests() {
    var releases = HeldInput()
    releases.press(.key(0), by: "g", window: 5)
    releases.press(.button(4), by: "g", window: 5)
    func key(_ code: UInt16, down: Bool, win: UInt32? = 5) -> Message { var m = Message(.key); m.code = code; m.down = down; m.win = win; return m }
    func button(_ btn: Int, _ kind: Message.MouseKind, code: UInt16? = nil) -> Message { var m = Message(.mouse); m.btn = btn; m.kind = kind; m.code = code; m.win = 5; return m }
    check("held input: letting go of a held key or button is a release", releases.isRelease(key(0, down: false), by: "g") && releases.isRelease(button(2, .up, code: 4), by: "g"))
    check("held input: pressing, moving or repeating is not", !releases.isRelease(key(0, down: true), by: "g") && !releases.isRelease(button(2, .drag, code: 4), by: "g"))
    check("held input: nor letting go of what isn't held", !releases.isRelease(key(1, down: false), by: "g") && !releases.isRelease(button(0, .up), by: "g"))
    check("held input: nor of what another viewer or window holds", !releases.isRelease(key(0, down: false), by: "h") && !releases.isRelease(key(0, down: false, win: 6), by: "g")
          && !releases.isRelease(key(0, down: false, win: nil), by: "g"))
    releases.release(.key(0), by: "g")
    check("held input: a second release is not", !releases.isRelease(key(0, down: false), by: "g"))

    let cmd: UInt16 = 55, shift: UInt16 = 56, w: UInt16 = 13
    var h = HeldInput()
    h.press(.key(cmd), by: "A", window: 1, mods: [.command])
    h.press(.key(w), by: "A", window: 1, mods: [.command])
    h.press(.button(0), by: "A", window: 2, at: CGPoint(x: 5, y: 6))
    check("held input: what a viewer pressed is held by that viewer alone", h.isHeld(.key(cmd), by: "A") && !h.isHeld(.key(cmd), by: "B"))
    expect("held input: a held button remembers where it was pressed", h.point(of: .button(0), by: "A"), CGPoint(x: 5, y: 6))
    expect("held input: and in which window", h.window(of: .button(0), by: "A"), 2)
    h.move(.button(0), by: "A", to: CGPoint(x: 9, y: 9))
    expect("held input: and where it was dragged", h.point(of: .button(0), by: "A"), CGPoint(x: 9, y: 9))
    h.move(.button(1), by: "A", to: CGPoint(x: 1, y: 1))
    check("held input: dragging a button that isn't down doesn't press it", !h.isHeld(.button(1), by: "A"))
    h.release(.key(w), by: "A")
    check("held input: a released key is no longer held", !h.isHeld(.key(w), by: "A"))
    h.press(.key(w), by: "A", window: 1, mods: [.command])

    var closed = h
    expect("held input: a closed window lets go of what was pressed in it, plain keys before modifiers",
           closed.drop(window: 1).map(\.item), [.key(w), .key(cmd)])
    expect("held input: and keeps the rest", closed.drop().map(\.item), [.button(0)])
    expect("held input: nothing is let go twice", closed.drop().count, 0)

    var both = h
    both.press(.key(cmd), by: "B", window: 1, mods: [.command])
    expect("held input: a key another viewer also holds stays down when one leaves", both.drop(by: "A").map(\.item), [.button(0), .key(w)])
    expect("held input: the last one lets it go", both.drop(by: "B").map(\.item), [.key(cmd)])
    expect("held input: which viewers hold keys, and in which window", h.keyHolders, [HeldInput.Holder(who: "A", window: 1)])
    expect("held input: a button is let go at its last point", h.drop(by: "A").first, HeldInput.Release(item: .button(0), point: CGPoint(x: 9, y: 9)))

    var m = HeldInput()
    m.press(.key(cmd), by: "A", window: 1, mods: [.command])
    m.press(.key(shift), by: "A", window: 1, mods: [.command, .shift])
    expect("held input: the modifiers down are those of the held modifier keys", m.modifiers(by: "A"), [.command, .shift])
    m.press(.key(0), by: "A", window: 1, mods: [.control])
    expect("held input: a letter adds none", m.modifiers(by: "A"), [.command, .shift])
    check("held input: nor does another viewer", m.modifiers(by: "B").isEmpty)
    m.release(.key(cmd), by: "A")
    m.release(.key(shift), by: "A")
    check("held input: none are left once both are up", m.modifiers(by: "A").isEmpty && m.modifiers().isEmpty)
    check("held input: a held button alone is no key", { var b = HeldInput(); b.press(.button(0), by: "A", window: 1); return b.keyHolders.isEmpty }())
}
