import CoreGraphics
import Foundation
import PortholeCore

private func announced(_ actions: [CompanionTracker.Action]) -> [String] {
    actions.map { if case .announce(let m, let who) = $0 { return "\(m.win ?? 0)>\(who)" } else { return "?" } }
}

func companionTests() {
    check("dialogs as windows: on by default", CompanionRules.enabled(stored: nil, environment: [:]))
    check("dialogs as windows: the saved switch turns it off", !CompanionRules.enabled(stored: false, environment: [:]))
    check("dialogs as windows: PORTHOLE_COMPANIONS=1 wins over the switch", CompanionRules.enabled(stored: false, environment: ["PORTHOLE_COMPANIONS": "1"]))
    check("dialogs as windows: PORTHOLE_COMPANIONS=0 turns it off for the run", !CompanionRules.enabled(stored: true, environment: ["PORTHOLE_COMPANIONS": "0"]))
    check("dialogs as windows: a junk saved value means on", CompanionRules.enabled(stored: "no", environment: [:]))

    let info: [String: Any] = ["kCGWindowNumber": NSNumber(value: 42), "kCGWindowOwnerPID": NSNumber(value: 7),
                               "kCGWindowOwnerName": "TextEdit", "kCGWindowLayer": NSNumber(value: 8),
                               "kCGWindowBounds": CGRect(x: 1, y: 2, width: 300, height: 200).dictionaryRepresentation]
    expect("snapshot: read from a CGWindowList entry", WindowSnapshot(cgInfo: info),
           WindowSnapshot(id: 42, pid: 7, owner: "TextEdit", layer: 8, bounds: CGRect(x: 1, y: 2, width: 300, height: 200)))
    check("snapshot: an entry without bounds is skipped", WindowSnapshot(cgInfo: ["kCGWindowNumber": NSNumber(value: 1), "kCGWindowOwnerPID": NSNumber(value: 1)]) == nil)

    let parent = WindowSnapshot(id: 10, pid: 100, owner: "Scratch", layer: 0, bounds: CGRect(x: 200, y: 100, width: 800, height: 600))
    let sheet = WindowSnapshot(id: 11, pid: 100, owner: "Scratch", layer: 0, bounds: CGRect(x: 350, y: 128, width: 500, height: 300))
    let alert = WindowSnapshot(id: 12, pid: 100, owner: "Scratch", layer: 8, bounds: CGRect(x: 3000, y: 300, width: 260, height: 160))
    let farDoc = WindowSnapshot(id: 13, pid: 100, owner: "Scratch", layer: 0, bounds: CGRect(x: 3000, y: 900, width: 600, height: 400))
    let menu = WindowSnapshot(id: 14, pid: 100, owner: "Scratch", layer: 101, bounds: CGRect(x: 300, y: 200, width: 200, height: 300))
    let savePanel = WindowSnapshot(id: 15, pid: 555, owner: "Open and Save Panel Service (Scratch)", layer: 0, bounds: CGRect(x: 300, y: 128, width: 600, height: 400))
    let otherApp = WindowSnapshot(id: 16, pid: 777, owner: "Safari", layer: 0, bounds: CGRect(x: 300, y: 150, width: 600, height: 400))
    let old = WindowSnapshot(id: 9, pid: 100, owner: "Scratch", layer: 0, bounds: CGRect(x: 250, y: 150, width: 400, height: 300))
    let tiny = WindowSnapshot(id: 17, pid: 100, owner: "Scratch", layer: 0, bounds: CGRect(x: 300, y: 150, width: 10, height: 10))
    let all = [parent, sheet, alert, farDoc, menu, savePanel, otherApp, old, tiny]
    let found = CompanionRules.candidates(of: parent, among: all, baseline: [9, 10], excluded: [], appActive: true).map(\.id)
    expect("companions: same-app window over it, modal alert anywhere, and the Save panel service", found, [11, 12, 15])
    check("companions: a new document window far away is not one", !found.contains(13))
    expect("companions: a far same-app window the app calls a dialog is one",
           CompanionRules.candidates(of: parent, among: [parent, farDoc], baseline: [10], excluded: [], appActive: true, isDialog: { $0.id == 13 }).map(\.id), [13])
    expect("companions: a far dialog only counts while the app is in front",
           CompanionRules.candidates(of: parent, among: [parent, farDoc], baseline: [10], excluded: [], appActive: false, isDialog: { $0.id == 13 }).map(\.id), [])
    check("companions: menus are left to the picture", !found.contains(14))
    check("companions: another app's window is never one", !found.contains(16))
    check("companions: a window open before sharing is not one", !found.contains(9))
    check("companions: slivers are ignored", !found.contains(17))
    expect("companions: already shared or attached windows are excluded",
           CompanionRules.candidates(of: parent, among: all, baseline: [9, 10], excluded: [11, 15], appActive: true).map(\.id), [12])
    expect("companions: a Save panel service window is only taken while the shared app is in front",
           CompanionRules.candidates(of: parent, among: all, baseline: [9, 10], excluded: [], appActive: false).map(\.id), [11, 12])
    var farPanel = savePanel
    farPanel.bounds.origin = CGPoint(x: 3200, y: 400)
    expect("companions: with the app in front its panel counts even on another display (a Stage-parked parent)",
           CompanionRules.candidates(of: parent, among: [parent, farPanel], baseline: [10], excluded: [], appActive: true).map(\.id), [15])
    var lockedPanel = alert
    lockedPanel.bundle = "com.1password.1password"
    expect("companions: never a window of a blocked app",
           CompanionRules.candidates(of: parent, among: [parent, lockedPanel], baseline: [10], excluded: [], appActive: true).map(\.id), [])
    var blockedParent = parent
    blockedParent.bundle = "com.bitwarden.desktop"
    expect("companions: nothing for a parent from a blocked app",
           CompanionRules.candidates(of: blockedParent, among: all, baseline: [9, 10], excluded: [], appActive: true).map(\.id), [])

    let offer = CompanionRules.message(child: sheet, parent: parent.bounds, parentID: 10)
    expect("offer: carries the type, child and parent", [offer.t == .companion, offer.win == 11, offer.of == 10], [true, true, true])
    expect("offer: offset from the parent's top-left", [offer.x, offer.y, offer.w, offer.h, offer.pw, offer.ph], [150, 28, 500, 300, 800, 600])
    expect("offer: survives the wire", Message.decode(offer.encoded()), offer)

    let screen = CGRect(x: 0, y: 0, width: 1512, height: 945)
    let picture = CGRect(x: 100, y: 100, width: 800, height: 600)
    expect("placement: an attached sheet sits at the same spot over the portal picture",
           CompanionRules.placement(offset: CGPoint(x: 150, y: 28), size: CGSize(width: 500, height: 300),
                                    parentSize: CGSize(width: 800, height: 600), picture: picture, screen: screen),
           CGRect(x: 250, y: 372, width: 500, height: 300))
    expect("placement: a smaller portal scales the companion with it",
           CompanionRules.placement(offset: CGPoint(x: 150, y: 28), size: CGSize(width: 500, height: 300),
                                    parentSize: CGSize(width: 1600, height: 1200), picture: picture, screen: screen),
           CGRect(x: 175, y: 536, width: 250, height: 150))
    expect("placement: a far-away alert is centred over the portal, a third down",
           CompanionRules.placement(offset: CGPoint(x: 2800, y: 200), size: CGSize(width: 260, height: 160),
                                    parentSize: CGSize(width: 800, height: 600), picture: picture, screen: screen),
           CGRect(x: 370, y: 393, width: 260, height: 160))
    expect("placement: kept on the viewer's screen",
           CompanionRules.placement(offset: CGPoint(x: 700, y: -40), size: CGSize(width: 400, height: 300),
                                    parentSize: CGSize(width: 800, height: 600), picture: CGRect(x: 1000, y: 600, width: 800, height: 600), screen: screen),
           CGRect(x: 1112, y: 645, width: 400, height: 300))

    var tr = CompanionTracker()
    let viewers: Set<String> = ["mac-a", "mac-b"]
    func parents(_ w: WindowSnapshot?, _ v: Set<String> = viewers) -> [UInt32: CompanionTracker.Parent] {
        [10: CompanionTracker.Parent(window: w, baseline: [9, 10], viewers: v, appActive: true)]
    }
    var asked: [[UInt32]] = []
    let a1 = tr.update(parents: parents(parent), windows: [parent, old, sheet, alert]) { _, ids in asked.append(ids); return [11] }
    expect("tracker: AX is asked once about the new windows", asked, [[11, 12]])
    expect("tracker: an attached sheet stays in the picture, the alert is offered to each viewer", announced(a1), ["12>mac-a", "12>mac-b"])
    expect("tracker: the alert is recorded under its parent", tr.parent(of: 12), 10)
    check("tracker: only viewers it was offered to may open it",
          tr.mayOpen(12, by: "mac-a", parentViewers: viewers) && !tr.mayOpen(12, by: "mac-c", parentViewers: viewers.union(["mac-c"])))
    check("tracker: nor a viewer that no longer has the parent open", !tr.mayOpen(12, by: "mac-a", parentViewers: ["mac-b"]))
    asked = []
    let a2 = tr.update(parents: parents(parent), windows: [parent, old, sheet, alert]) { _, ids in asked.append(ids); return [] }
    check("tracker: nothing new means no AX calls and no messages", asked.isEmpty && a2.isEmpty)
    let a3 = tr.update(parents: parents(parent, viewers.union(["mac-c"])), windows: [parent, sheet, alert]) { _, _ in [] }
    expect("tracker: a viewer who joins later is offered it once", announced(a3), ["12>mac-c"])
    var movedAlert = alert
    movedAlert.bounds.origin.x += 20
    let a4 = tr.update(parents: parents(parent, viewers.union(["mac-c"])), windows: [parent, sheet, movedAlert]) { _, _ in [] }
    expect("tracker: a moved companion is offered again to everyone", a4.count, 3)
    var farAlert = movedAlert
    farAlert.layer = 0
    let sticky = tr.update(parents: parents(parent, viewers.union(["mac-c"])), windows: [parent, sheet, farAlert]) { _, _ in [] }
    check("tracker: once offered it stays a companion even if it no longer looks like one", sticky.isEmpty && tr.parent(of: 12) == 10)
    let blink = tr.update(parents: parents(parent), windows: [parent, sheet]) { _, _ in [] }
    check("tracker: missing from one window list is not yet gone", blink.isEmpty && tr.parent(of: 12) == 10)
    let a5 = tr.update(parents: parents(parent), windows: [parent, sheet]) { _, _ in [] }
    expect("tracker: missing twice, the alert is reported gone with who was told", a5, [.gone(12, told: ["mac-a", "mac-b", "mac-c"])])
    check("tracker: and forgotten", tr.parent(of: 12) == nil)
    check("tracker: an open for it now is known to be for a closed dialog", tr.wasCompanion(12) && !tr.wasCompanion(11))
    _ = tr.update(parents: parents(parent), windows: [parent, savePanel]) { _, _ in [] }
    let a6 = tr.update(parents: [:], windows: [savePanel]) { _, _ in [] }
    expect("tracker: companions go when their parent stops being shared", a6, [.gone(15, told: viewers)])
    _ = tr.update(parents: parents(parent), windows: [parent, savePanel]) { _, _ in [] }
    expect("tracker: switching the feature off closes every companion", tr.removeAll(), [.gone(15, told: viewers)])
    check("tracker: nothing left after that", tr.records.isEmpty)
    var two = CompanionTracker()
    let neighbour = WindowSnapshot(id: 20, pid: 100, owner: "Scratch", layer: 0, bounds: CGRect(x: 260, y: 160, width: 800, height: 600))
    let bothParents = [UInt32(10): CompanionTracker.Parent(window: parent, baseline: [10, 20], viewers: ["mac-a"]),
                       20: CompanionTracker.Parent(window: neighbour, baseline: [10, 20], viewers: ["mac-a"])]
    let a7 = two.update(parents: bothParents, windows: [parent, neighbour, sheet]) { p, _ in p == 20 ? [11] : [] }
    check("tracker: a sheet belongs to the window it is attached to, not to another shared window beside it", a7.isEmpty && two.parent(of: 11) == nil)
    var re = CompanionTracker()
    let only: Set<String> = ["mac-a"]
    _ = re.update(parents: parents(parent, only), windows: [parent, alert]) { _, _ in [] }
    re.release(12, by: "mac-a")
    check("reopen: a viewer that closed the dialog is not offered it again",
          re.update(parents: parents(parent, only), windows: [parent, alert]) { _, _ in [] }.isEmpty)
    var nudged = alert
    nudged.bounds.origin.y += 5
    check("reopen: not even when it moves", re.update(parents: parents(parent, only), windows: [parent, nudged]) { _, _ in [] }.isEmpty)
    _ = re.update(parents: parents(parent, []), windows: [parent, nudged]) { _, _ in [] }
    expect("reopen: after closing and reopening the parent it is offered again",
           announced(re.update(parents: parents(parent, only), windows: [parent, nudged]) { _, _ in [] }), ["12>mac-a"])
    re.parentReleased(10, by: "mac-a")
    expect("reopen: closing and reopening the parent between two polls also re-offers it",
           announced(re.update(parents: parents(parent, only), windows: [parent, nudged]) { _, _ in [] }), ["12>mac-a"])
    var parentMoved = parent
    parentMoved.bounds.size.width += 100
    let pm = re.update(parents: parents(parentMoved, only), windows: [parentMoved, nudged]) { _, _ in [] }
    expect("reopen: a resized parent re-offers with its new size", pm.compactMap { if case .announce(let m, _) = $0 { return m.pw } else { return nil } }, [900])

    var many = CompanionTracker()
    for i in 0..<100 {
        let w = WindowSnapshot(id: UInt32(1000 + i), pid: 100, owner: "Scratch", layer: 8, bounds: CGRect(x: 300, y: 200, width: 200, height: 100))
        _ = many.update(parents: parents(parent), windows: [parent, w]) { _, _ in [] }
        _ = many.update(parents: [:], windows: []) { _, _ in [] }
    }
    expect("tracker: it remembers only the last 64 closed dialogs", many.retired.count, CompanionTracker.retiredLimit)
}

func guestFamilyTests() {
    let parent = WindowSnapshot(id: 10, pid: 100, owner: "Scratch", layer: 0, bounds: CGRect(x: 200, y: 100, width: 800, height: 600))
    let document = WindowFacts(subrole: "AXStandardWindow", modal: false, closeButton: true, minimizable: true, document: true)
    let dialog = WindowFacts(subrole: "AXDialog", modal: false, closeButton: true, minimizable: false, document: false)
    func over(_ id: UInt32, pid: Int32 = 100, owner: String = "Scratch", layer: Int = 0, bundle: String? = nil) -> WindowSnapshot {
        WindowSnapshot(id: id, pid: pid, owner: owner, layer: layer, bounds: CGRect(x: 400, y: 200, width: 300, height: 200), bundle: bundle)
    }
    func family(_ c: WindowSnapshot, _ facts: WindowFacts?, attached: Set<UInt32> = [], baseline: Set<UInt32> = [10], active: Bool = true) -> Set<UInt32> {
        var known = [UInt32(10): document]
        known[c.id] = facts
        return GuestFamily.members(of: parent, in: tree([c, parent]), baseline: baseline, facts: known, attached: attached, appActive: active)
    }
    func tree(_ windows: [WindowSnapshot], _ parents: [UInt32: UInt32] = [:], hidden: [WindowSnapshot] = []) -> WindowTree {
        WindowTree(onScreen: windows, parents: { ids in parents.filter { ids.contains($0.key) } }, lookup: { id in hidden.first { $0.id == id } })
    }
    func facts(_ subrole: String?, modal: Bool = false, close: Bool = false, mini: Bool = false, document: Bool = false) -> WindowFacts {
        WindowFacts(subrole: subrole, modal: modal, closeButton: close, minimizable: mini, document: document)
    }

    expect("guest family: a new document window over the shared one is not in it", family(over(11), document), [])
    expect("guest family: nor one without a file yet", family(over(11), facts("AXStandardWindow", close: true, mini: true)), [])
    expect("guest family: nor one coming back from the Dock, which calls itself a dialog until it is there", family(over(11), facts("AXDialog", close: true, mini: true)), [])
    expect("guest family: nor a document window that floats above others", family(over(11, layer: 3), facts("AXStandardWindow", close: true, mini: true)), [])
    expect("guest family: nor a document window without a frame", family(over(11), facts("AXDialog")), [])
    expect("guest family: nor that one floating", family(over(11, layer: 3), facts("AXDialog")), [])
    expect("guest family: nor a panel that shows a file", family(over(11, layer: 3), facts("AXFloatingWindow", close: true, document: true)), [])
    expect("guest family: nor a panel that can be minimised", family(over(11), facts("AXDialog", close: true, mini: true)), [])
    expect("guest family: nor a window the app doesn't describe", family(over(11), facts(nil)), [])
    expect("guest family: nor a window the app doesn't list, such as another window's sheet", family(over(11), nil), [])
    expect("guest family: its own sheet is in it", family(over(11), nil, attached: [11]), [11])
    expect("guest family: also while the app is in the background", family(over(11), nil, attached: [11], active: false), [11])
    expect("guest family: a dialog is", family(over(11), dialog), [11])
    expect("guest family: a modal alert is", family(over(11, layer: 8), facts("AXDialog", modal: true)), [11])
    expect("guest family: a dialog that was open before sharing is not", family(over(11), dialog, baseline: [10, 11]), [])
    expect("guest family: a floating tool panel is", family(over(11, layer: 3), facts("AXFloatingWindow", close: true)), [11])
    expect("guest family: a floating window that the app doesn't list is not, such as its icon in the menu bar", family(over(11, layer: 25), nil), [])
    expect("guest family: a borderless popup above other windows is", family(over(11, layer: 25), facts("AXUnknown")), [11])
    expect("guest family: a borderless window at the normal level is not", family(over(11), facts("AXUnknown")), [])
    expect("guest family: another app's dialog never is", family(over(11, pid: 200, owner: "Mail"), dialog), [])
    expect("guest family: not even when it claims to be attached", family(over(11, pid: 200, owner: "Mail"), nil, attached: [11]), [])
    expect("guest family: a password manager's window never is", family(over(11, layer: 8, bundle: "com.1password.1password"), facts("AXDialog", modal: true)), [])

    func drawnFamily(_ facts: [UInt32: WindowFacts], _ t: WindowTree, attached: Set<UInt32> = [], baseline: Set<UInt32> = [10]) -> Set<UInt32> {
        GuestFamily.members(of: parent, in: t, baseline: baseline, facts: facts, attached: attached, appActive: true)
    }

    let service = "Open and Save Panel Service"
    for name in ["open-panel", "save-panel"] {
        var panel = facts("AXStandardWindow")
        panel.identifier = name
        expect("guest family: a free-standing \(name) is", family(over(11), panel), [11])
        panel.closeButton = true
        expect("guest family: a window with a close button that is only called \(name) is not", family(over(11), panel), [])
    }
    expect("guest family: another plain window without a close button is not", family(over(11), facts("AXStandardWindow")), [])
    func withPanel(_ owner: String, sheet: [UInt32] = [], facts more: [UInt32: WindowFacts] = [:], at bounds: CGRect? = nil,
                   parents: [UInt32: UInt32] = [:], active: Bool = true) -> Bool {
        var panel = over(12, pid: 555, owner: owner)
        panel.bounds = bounds ?? panel.bounds
        return GuestFamily.members(of: parent, in: tree([panel, over(11), parent], parents), baseline: [10], facts: more.merging([10: document]) { a, _ in a },
                                   attached: Set(sheet), appActive: active).contains(12)
    }
    check("guest family: a panel service window that fills the window's own sheet is", withPanel(service, sheet: [11]))
    check("guest family: also when it names the app, even in the background", withPanel("\(service) (Scratch)", sheet: [11], active: false))
    check("guest family: one that fills the app's modal panel is", withPanel(service, facts: [11: facts("AXDialog", modal: true)]))
    check("guest family: one that hangs from the shared window is", withPanel(service, parents: [12: 10]))
    check("guest family: one that fills nothing is not, whatever it is called", !withPanel(service) && !withPanel("\(service) (Scratch)"))
    check("guest family: nor one that only fills a tool window", !withPanel(service, facts: [11: dialog]))
    check("guest family: nor one that hangs from another window", !withPanel(service, sheet: [11], parents: [12: 20]))
    check("guest family: nor another app's over the sheet", !withPanel("\(service) (Mail)", sheet: [11]))
    check("guest family: nor one of an app whose name only starts the same", !withPanel("\(service) (Scratch Pro)", sheet: [11]))
    check("guest family: nor one that names no app while the shared app is in the background", !withPanel(service, sheet: [11], active: false))
    check("guest family: nor a larger one that merely covers the sheet", !withPanel(service, sheet: [11], at: CGRect(x: 380, y: 180, width: 500, height: 400)))
    check("guest family: nor a small one on the sheet", !withPanel(service, sheet: [11], at: CGRect(x: 420, y: 220, width: 100, height: 80)))
    let drop = over(14, pid: 555, owner: service, layer: GuestPointer.menuLayer)
    expect("guest family: the panel service's hidden window is when one of its menus is open",
           drawnFamily([10: document], tree([drop, over(11), parent], [14: 12], hidden: [over(12, pid: 555, owner: service)]), attached: [11]), [11, 12])

    let all = [over(11), over(12, layer: 25), parent]
    expect("guest family: an app that doesn't answer has none",
           GuestFamily.members(of: parent, in: tree(all), baseline: [10], facts: [:], attached: [], appActive: true), [])
    expect("guest family: nor one that doesn't list the shared window itself",
           GuestFamily.members(of: parent, in: tree(all), baseline: [10], facts: [11: dialog], attached: [], appActive: true), [])
    expect("guest family: the app is asked only about its own new windows and panels",
           GuestFamily.suspects(of: parent, in: tree([over(9), over(11), over(13, pid: 200, owner: "Mail"), parent]), baseline: [9, 10]).map(\.id), [11])

    let hiddenAlert = over(31, layer: 8), glass = over(32, layer: 8)
    let drawn = tree([glass, parent], [32: 31], hidden: [hiddenAlert])
    expect("window tree: a window that only its parent link names is added", drawn.ids, [10, 31, 32])
    expect("window tree: also the parent of that one", tree([glass, parent], [32: 31, 31: 30], hidden: [hiddenAlert, over(30)]).ids, [10, 30, 31, 32])
    expect("window tree: one that can't be looked up is left out", tree([glass, parent], [32: 31]).ids, [10, 32])
    expect("guest family: an alert that the system draws in a window of its own is, with that window",
           drawnFamily([10: document, 31: facts("AXDialog", modal: true)], drawn), [31, 32])
    expect("guest family: such an alert that was open before sharing is not, nor its drawing",
           drawnFamily([10: document, 31: facts("AXDialog", modal: true)], drawn, baseline: drawn.ids), [])
    expect("guest family: as a sheet it is", drawnFamily([10: document], tree([over(34), parent], [34: 33, 33: 10], hidden: [over(33)]), attached: [33]).contains(33), true)
    let otherDocument = over(20)
    expect("guest family: a popup that hangs from another document window is not",
           drawnFamily([10: document, 20: document], tree([over(21, layer: 25), otherDocument, parent], [21: 20])), [])
    expect("guest family: nor one that hangs from a window nobody knows",
           drawnFamily([10: document], tree([over(21, layer: 25), parent], [21: 99])), [])
    let bubble = facts("AXUnknown")
    let hung = tree([over(52), over(51), over(20), parent], [51: 10, 52: 51])
    expect("window tree: what hangs from a window, at any depth", hung.under(10), [51, 52])
    expect("guest family: a frameless window that hangs from the shared one is, and one that hangs from that",
           drawnFamily([10: document, 20: document, 51: bubble, 52: bubble], hung), [51, 52])
    expect("guest family: also when it was open before sharing", drawnFamily([10: document, 51: bubble, 52: bubble], hung, baseline: hung.ids), [51, 52])
    expect("guest family: a popover, which the app doesn't list, is", drawnFamily([10: document], tree([over(51), parent], [51: 10])), [51])
    expect("guest family: a suggestion list that hangs from the shared window, which the app may not list, is",
           drawnFamily([10: document], tree([over(51, layer: 25), parent], [51: 10])), [51])
    expect("guest family: what hangs from the app's icon in the menu bar is not",
           drawnFamily([10: document], tree([over(52, layer: 25), over(51, layer: 25), parent], [52: 51])), [])
    for (name, theirs) in [("a document window", document), ("a new one without a file", facts("AXStandardWindow", close: true, mini: true)),
                           ("a standard window that can't be minimised", facts("AXStandardWindow", close: true)),
                           ("a window that shows a file", facts("AXUnknown", document: true)), ("a window the app doesn't describe", facts(nil))] {
        expect("guest family: \(name) that hangs from the shared one is not, nor what hangs from it",
               drawnFamily([10: document, 51: theirs, 52: bubble], hung), [])
    }
    expect("guest family: nor a frameless window that hangs from another document",
           drawnFamily([10: document, 20: document, 51: bubble], tree([over(51), over(20), parent], [51: 20])), [])
    expect("guest family: nor another app's window that claims to hang from the shared one",
           drawnFamily([10: document], tree([over(51, pid: 200, owner: "Mail"), parent], [51: 10])), [])
    expect("guest family: nor any when the app doesn't answer", drawnFamily([:], hung), [])

    let before: [UInt32: Set<UInt32>] = [10: [10, 20], 30: [30]]
    expect("guest family: the windows from before sharing are the window's own", GuestFamily.baseline(of: 30, parent: 10, in: before), [30])
    expect("guest family: or for a dialog, those of the window it belongs to", GuestFamily.baseline(of: 11, parent: 10, in: before), [10, 20])
    expect("guest family: once that window has closed they are unknown, so there is no family", GuestFamily.baseline(of: 11, parent: 10, in: [30: [30]]), nil)
    expect("guest family: also for a window that belongs to none", GuestFamily.baseline(of: 11, parent: nil, in: before), nil)

    let menu = GuestPointer.menuLayer
    let menus = tree([over(41, layer: menu)], [41: 40, 40: 10], hidden: [over(40, layer: menu), parent])
    expect("window tree: a submenu was opened from the window its menu hangs from", menus.opener(of: 41), 10)
    expect("window tree: a menu that hangs from nothing has no opener", tree([over(41, layer: menu)]).opener(of: 41), nil)
    expect("window tree: a menu whose opener can't be looked up still names it", tree([over(41, layer: menu)], [41: 20]).opener(of: 41), 20)

    var families = GuestFamilies()
    families.set([11, 12], of: 10)
    check("guest families: windows no one has looked at yet aren't judged", !families.haveJudged([11], of: 10) && families.haveJudged([], of: 10))
    families.set([11, 12], of: 10, judged: [11, 12, 13])
    check("guest families: those looked at are, in the family or not", families.haveJudged([11, 13], of: 10) && !families.haveJudged([11, 14], of: 10)
          && !families.haveJudged([11], of: 20))
    expect("guest families: a window's own", families.members(of: 10), [11, 12])
    expect("guest families: another window has none", families.members(of: 20), [])
    check("guest families: the parent of a dialog", families.has(11, of: 10) && !families.has(11, of: 20) && !families.has(13, of: 10))
    families.keep(parents: [10], onScreen: [10, 12])
    expect("guest families: a closed window leaves at once", families.members(of: 10), [12])
    families.keep(parents: [], onScreen: [10, 12])
    expect("guest families: all leave with their window", families.members(of: 10), [])

    families.set([11], of: 10)
    families.set(menus: [40: 10, 41: 11, 42: 20])
    check("guest families: a menu of the window or of its dialog belongs to it", families.has(40, of: 10) && families.has(41, of: 10))
    check("guest families: a menu of another window doesn't", !families.has(42, of: 10) && !families.has(40, of: 20))
    expect("guest families: a menu is never one of the windows that input is checked against", families.members(of: 10), [11])
    families.set(menus: [:])
    check("guest families: a menu without an owner now is out at once", !families.has(40, of: 10))

    var tr = CompanionTracker()
    let near = over(11)
    let shared = [UInt32(10): CompanionTracker.Parent(window: parent, baseline: [10], viewers: ["mac-a", "guest-b"], appActive: true)]
    var allowed = false
    func poll() -> [String] {
        announced(tr.update(parents: shared, windows: [near, parent], offers: { who, _, _ in who == "mac-a" || allowed }) { _, _ in [] })
    }
    expect("tracker: a guest isn't told of a window outside the family, a Mac is", poll(), ["11>mac-a"])
    check("tracker: nor may it open it", !tr.mayOpen(11, by: "guest-b", parentViewers: ["mac-a", "guest-b"]))
    allowed = true
    expect("tracker: once it is in the family the guest is told", poll(), ["11>guest-b"])
    check("tracker: and may open it", tr.mayOpen(11, by: "guest-b", parentViewers: ["mac-a", "guest-b"]))
    allowed = false
    _ = poll()
    check("tracker: and no longer when it leaves the family", !tr.mayOpen(11, by: "guest-b", parentViewers: ["mac-a", "guest-b"])
          && tr.mayOpen(11, by: "mac-a", parentViewers: ["mac-a", "guest-b"]))

    var mt = CompanionTracker()
    let rightClick = over(40, layer: menu), sheet = over(33)
    let both = [UInt32(10): CompanionTracker.Parent(window: parent, baseline: [10], viewers: ["mac-a", "guest-b"], appActive: true)]
    func menuPoll(_ windows: [WindowSnapshot], _ menus: [UInt32: UInt32], guest: Bool = true) -> [CompanionTracker.Action] {
        mt.update(parents: both, windows: windows + [parent], offers: { who, _, _ in who == "mac-a" || guest }, menus: menus) { _, ids in Set(ids).intersection([33]) }
    }
    expect("tracker: a menu that nothing ties to the window isn't offered", menuPoll([rightClick], [:]).count, 0)
    expect("tracker: nor one of a window that isn't shared", menuPoll([rightClick], [40: 20]).count, 0)
    expect("tracker: the window's own is offered to everyone", announced(menuPoll([rightClick], [40: 10])), ["40>guest-b", "40>mac-a"])
    expect("tracker: once", menuPoll([rightClick], [40: 10]).count, 0)
    expect("tracker: when it closes it is gone at once", menuPoll([], [:]), [.gone(40, told: ["mac-a", "guest-b"])])
    _ = menuPoll([rightClick], [40: 10])
    expect("tracker: also when it is still there but no longer shown to be the window's", menuPoll([rightClick], [:]), [.gone(40, told: ["mac-a", "guest-b"])])
    var pair = CompanionTracker()
    let neighbour = over(20)
    let shares = both.merging([20: CompanionTracker.Parent(window: neighbour, baseline: [10, 20], viewers: ["mac-c"])]) { a, _ in a }
    func pairPoll(_ owner: UInt32) -> [CompanionTracker.Action] { pair.update(parents: shares, windows: [rightClick, neighbour, parent], menus: [40: owner]) { _, _ in [] } }
    _ = pairPoll(10)
    expect("tracker: a menu that turns up at another shared window is gone from the first", pairPoll(20), [.gone(40, told: ["mac-a", "guest-b"])])
    expect("tracker: and then offered at the other", announced(pairPoll(20)), ["40>mac-c"])
    _ = menuPoll([sheet], [:])
    expect("tracker: a menu in the window's sheet is offered over the window", mt.parent(of: 33) == nil ? announced(menuPoll([rightClick, sheet], [40: 33])) : [], ["40>guest-b", "40>mac-a"])
    expect("tracker: that menu's parent is the shared window", mt.parent(of: 40), 10)
}
