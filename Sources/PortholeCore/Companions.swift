import CoreGraphics
import Foundation

public struct WindowSnapshot: Equatable, Sendable {
    public var id: UInt32
    public var pid: Int32
    public var owner: String
    public var layer: Int
    public var bounds: CGRect
    public var bundle: String?

    public init(id: UInt32, pid: Int32, owner: String, layer: Int, bounds: CGRect, bundle: String? = nil) {
        self.id = id; self.pid = pid; self.owner = owner; self.layer = layer; self.bounds = bounds; self.bundle = bundle
    }

    public init?(cgInfo d: [String: Any]) {
        guard let n = (d["kCGWindowNumber"] as? NSNumber)?.uint32Value,
              let pid = (d["kCGWindowOwnerPID"] as? NSNumber)?.int32Value,
              let b = d["kCGWindowBounds"] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: b) else { return nil }
        self.init(id: n, pid: pid, owner: d["kCGWindowOwnerName"] as? String ?? "",
                  layer: (d["kCGWindowLayer"] as? NSNumber)?.intValue ?? 0, bounds: rect)
    }
}

public struct WindowTree: Equatable, Sendable {
    public private(set) var windows: [WindowSnapshot]
    public private(set) var parents: [UInt32: UInt32] = [:]
    private var named: Set<UInt32> = []

    public init(onScreen: [WindowSnapshot], parents ask: ([UInt32]) -> [UInt32: UInt32], lookup: (UInt32) -> WindowSnapshot?) {
        windows = onScreen
        var known = Set(onScreen.map(\.id))
        var asked = onScreen.map(\.id)
        while !asked.isEmpty {
            let found = ask(asked)
            parents.merge(found) { _, new in new }
            let hidden = Set(found.values).subtracting(known).sorted().compactMap(lookup)
            windows += hidden
            asked = hidden.map(\.id)
            known.formUnion(asked)
        }
    }

    public var ids: Set<UInt32> { Set(windows.map(\.id)) }

    public func under(_ window: UInt32) -> Set<UInt32> {
        var found = Set<UInt32>()
        while let next = parents.first(where: { !found.contains($0.key) && ($0.value == window || found.contains($0.value)) }) { found.insert(next.key) }
        return found
    }

    public func opener(of menu: UInt32) -> UInt32? {
        var at = menu
        for _ in windows {
            guard let up = parents[at] else { return nil }
            guard windows.first(where: { $0.id == up })?.layer == GuestPointer.menuLayer else { return up }
            at = up
        }
        return at
    }

    private var looseMenus: [WindowSnapshot] { windows.filter { GuestPointer.isMenu($0) && parents[$0.id] == nil } }

    public var hasLooseMenus: Bool { !looseMenus.isEmpty }

    public mutating func nameOwners(_ owner: (WindowSnapshot) -> UInt32?) {
        for menu in looseMenus {
            guard let owner = owner(menu) else { continue }
            parents[menu.id] = owner
            named.insert(menu.id)
        }
    }

    public var separateMenus: [UInt32: UInt32] {
        let separate = named.reduce(into: named) { $0.formUnion(under($1)) }
        return windows.filter { GuestPointer.isMenu($0) && separate.contains($0.id) }.reduce(into: [:]) { $0[$1.id] = opener(of: $1.id) }
    }
}

public enum CompanionRules {
    public static let settingKey = "showDialogsAsWindows"
    public static let envKey = "PORTHOLE_COMPANIONS"
    public static let nearMargin: CGFloat = 48
    public static let layers = 0...100
    public static let minSize = CGSize(width: 24, height: 24)
    public static let pollSeconds: Double = 0.4
    public static let panelServices = ["Open and Save Panel Service", "openAndSavePanelService", "QuickLookUIService", "PrintUIService", "PrinterProxy"]

    public static func enabled(stored: Any?, environment: [String: String]) -> Bool {
        switch environment[envKey] {
        case "0": return false
        case "1": return true
        default: return stored as? Bool ?? true
        }
    }

    public static func isPanelService(_ owner: String) -> Bool {
        panelServices.contains { owner.localizedCaseInsensitiveContains($0) }
    }

    public static func isNear(_ child: CGRect, _ parent: CGRect) -> Bool {
        parent.insetBy(dx: -nearMargin, dy: -nearMargin).intersects(child)
    }

    public static func isBlocked(_ bundle: String?) -> Bool {
        guard let bundle else { return false }
        return WindowFilter.blockedBundles.contains(bundle) || WindowFilter.systemBundles.contains(bundle)
    }

    public static func candidates(of parent: WindowSnapshot, among windows: [WindowSnapshot], baseline: Set<UInt32>,
                                  excluded: Set<UInt32>, appActive: Bool, isDialog: (WindowSnapshot) -> Bool = { _ in false }) -> [WindowSnapshot] {
        guard !isBlocked(parent.bundle) else { return [] }
        return windows.filter { c in
            guard c.id != parent.id, !baseline.contains(c.id), !excluded.contains(c.id), layers.contains(c.layer),
                  c.bounds.width >= minSize.width, c.bounds.height >= minSize.height, !isBlocked(c.bundle) else { return false }
            if c.pid == parent.pid { return isNear(c.bounds, parent.bounds) || c.layer > 0 || (appActive && isDialog(c)) }
            return appActive && isPanelService(c.owner)
        }
    }

    public static func message(child: WindowSnapshot, parent: CGRect, parentID: UInt32) -> Message {
        var m = Message(.companion)
        m.win = child.id
        m.of = parentID
        m.x = child.bounds.minX - parent.minX
        m.y = child.bounds.minY - parent.minY
        m.w = child.bounds.width
        m.h = child.bounds.height
        m.pw = parent.width
        m.ph = parent.height
        return m
    }

    public static func placement(offset: CGPoint, size: CGSize, parentSize: CGSize, picture: CGRect, screen: CGRect) -> CGRect {
        guard parentSize.width > 0, parentSize.height > 0, picture.width > 0 else {
            return CGRect(origin: picture.origin, size: size)
        }
        let scale = picture.width / parentSize.width
        let w = (size.width * scale).rounded(), h = (size.height * scale).rounded()
        let hostRect = CGRect(origin: offset, size: size)
        let attached = isNear(hostRect, CGRect(origin: .zero, size: parentSize))
        var x: CGFloat, top: CGFloat
        if attached {
            x = picture.minX + offset.x * scale
            top = picture.maxY - offset.y * scale
        } else {
            x = picture.midX - w / 2
            top = picture.maxY - max(0, (picture.height - h) / 3)
        }
        var r = CGRect(x: x.rounded(), y: (top - h).rounded(), width: w, height: h)
        if screen.width > 0, screen.height > 0 {
            r.origin.x = min(max(r.minX, screen.minX), max(screen.minX, screen.maxX - r.width))
            r.origin.y = min(max(r.minY, screen.minY), max(screen.minY, screen.maxY - r.height))
        }
        return r
    }
}

public struct WindowFacts: Equatable, Sendable {
    public var subrole: String?
    public var modal: Bool
    public var closeButton: Bool
    public var minimizable: Bool
    public var document: Bool
    public var identifier: String?

    public init(subrole: String?, modal: Bool, closeButton: Bool, minimizable: Bool, document: Bool, identifier: String? = nil) {
        self.subrole = subrole; self.modal = modal; self.closeButton = closeButton; self.minimizable = minimizable; self.document = document
        self.identifier = identifier
    }

    public var isFilePanel: Bool {
        ["open-panel", "save-panel"].contains(identifier) && !closeButton && !minimizable && !document
    }
}

public enum GuestFamily {
    public static func baseline(of window: UInt32, parent: UInt32?, in baselines: [UInt32: Set<UInt32>]) -> Set<UInt32>? {
        baselines[window] ?? parent.flatMap { baselines[$0] }
    }

    public static func suspects(of parent: WindowSnapshot, in tree: WindowTree, baseline: Set<UInt32>) -> [WindowSnapshot] {
        CompanionRules.candidates(of: parent, among: tree.windows, baseline: baseline.subtracting(tree.under(parent.id)), excluded: [], appActive: true, isDialog: { _ in true })
    }

    public static func members(of parent: WindowSnapshot, in tree: WindowTree, baseline: Set<UInt32>,
                               facts: [UInt32: WindowFacts], attached: Set<UInt32>, appActive: Bool) -> Set<UInt32> {
        let suspects = suspects(of: parent, in: tree, baseline: baseline)
        var family = Set<UInt32>()
        func isHost(_ w: WindowSnapshot) -> Bool { w.pid == parent.pid && (attached.contains(w.id) || facts[w.id]?.modal == true || facts[w.id]?.isFilePanel == true) }
        func joins(_ c: WindowSnapshot) -> Bool {
            if attached.contains(c.id) { return true }
            let up = tree.parents[c.id]
            let hangs = up == parent.id || up.map(family.contains) == true
            guard hangs || up == nil else { return false }
            guard c.pid == parent.pid else {
                return isPanel(c.owner, of: parent.owner, appActive: appActive) && (hangs || suspects.contains { family.contains($0.id) && isHost($0) && fills(c.bounds, $0.bounds) })
            }
            return facts[parent.id] != nil && (belongs(facts[c.id], layer: c.layer) || (hangs && mayHang(facts[c.id])))
        }
        while let next = suspects.first(where: { !family.contains($0.id) && joins($0) }) { family.insert(next.id) }
        return family
    }

    private static func fills(_ panel: CGRect, _ host: CGRect) -> Bool {
        host.insetBy(dx: -2, dy: -2).contains(panel) && panel.width * panel.height * 2 >= host.width * host.height
    }

    private static func isPanel(_ service: String, of app: String, appActive: Bool) -> Bool {
        service.contains("(") ? service.hasSuffix("(\(app))") : appActive
    }

    private static func mayHang(_ facts: WindowFacts?) -> Bool {
        guard let facts else { return true }
        return !facts.document && !facts.minimizable && facts.subrole != nil && facts.subrole != "AXStandardWindow"
    }

    private static func belongs(_ facts: WindowFacts?, layer: Int) -> Bool {
        guard let facts, !facts.document, let subrole = facts.subrole else { return false }
        if facts.modal || facts.isFilePanel { return true }
        guard !facts.minimizable else { return false }
        switch subrole {
        case "AXStandardWindow": return false
        case "AXDialog": return facts.closeButton
        case "AXSystemDialog": return facts.closeButton || layer > 0
        default: return layer > 0
        }
    }
}

public struct GuestFamilies: Equatable, Sendable {
    private var members: [UInt32: Set<UInt32>] = [:]
    private var menus: [UInt32: UInt32] = [:]
    private var judged: [UInt32: Set<UInt32>] = [:]

    public init() {}

    public func members(of parent: UInt32) -> Set<UInt32> { members[parent] ?? [] }

    public func has(_ child: UInt32, of parent: UInt32) -> Bool {
        let window = menus[child] ?? child
        return members(of: parent).contains(window) || (window != child && window == parent)
    }

    public mutating func set(menus owners: [UInt32: UInt32]) { menus = owners }

    public mutating func set(_ children: Set<UInt32>, of parent: UInt32, judged ids: Set<UInt32> = []) {
        members[parent] = children
        judged[parent] = ids
    }

    public func haveJudged(_ ids: Set<UInt32>, of parent: UInt32) -> Bool { ids.isSubset(of: judged[parent] ?? []) }

    public mutating func keep(parents: Set<UInt32>, onScreen: Set<UInt32>) {
        members = members.filter { parents.contains($0.key) }.mapValues { $0.intersection(onScreen) }
        judged = judged.filter { parents.contains($0.key) }
    }
}

public struct CompanionTracker: Sendable {
    public struct Record: Equatable, Sendable {
        public var parent: UInt32
        public var bounds: CGRect
        public var parentBounds: CGRect
        public var told: Set<String>
        public var declined: Set<String>
        public var isMenu = false
    }

    public struct Parent: Sendable {
        public var window: WindowSnapshot?
        public var baseline: Set<UInt32>
        public var viewers: Set<String>
        public var appActive: Bool

        public init(window: WindowSnapshot?, baseline: Set<UInt32>, viewers: Set<String>, appActive: Bool = false) {
            self.window = window; self.baseline = baseline; self.viewers = viewers; self.appActive = appActive
        }
    }

    public enum Action: Equatable, Sendable {
        case announce(Message, to: String)
        case gone(UInt32, told: Set<String>)
    }

    public static let missesBeforeGone = 2
    public static let retiredLimit = 64

    public private(set) var records: [UInt32: Record] = [:]
    private var attached: [UInt32: UInt32] = [:]
    public private(set) var retired: [UInt32] = []
    private var misses: [UInt32: Int] = [:]

    public init() {}

    public func parent(of child: UInt32) -> UInt32? { records[child]?.parent }

    private func home(of window: UInt32, in parents: Set<UInt32>) -> UInt32? {
        parents.contains(window) ? window : records[window]?.parent ?? attached[window]
    }

    public func mayOpen(_ child: UInt32, by who: String, parentViewers: Set<String>) -> Bool {
        records[child]?.told.contains(who) == true && parentViewers.contains(who)
    }

    public mutating func release(_ child: UInt32, by who: String) {
        records[child]?.told.remove(who)
        records[child]?.declined.insert(who)
    }

    public mutating func parentReleased(_ parent: UInt32, by who: String) {
        for id in records.keys where records[id]?.parent == parent {
            records[id]?.told.remove(who)
            records[id]?.declined.remove(who)
        }
    }

    public func wasCompanion(_ id: UInt32) -> Bool { records[id] == nil && retired.contains(id) }

    private mutating func retire(_ id: UInt32) -> Action? {
        misses[id] = nil
        guard let r = records.removeValue(forKey: id) else { return nil }
        retired.removeAll { $0 == id }
        retired.append(id)
        if retired.count > Self.retiredLimit { retired.removeFirst(retired.count - Self.retiredLimit) }
        return .gone(id, told: r.told)
    }

    public mutating func update(parents: [UInt32: Parent], windows: [WindowSnapshot],
                                isDialog: (WindowSnapshot) -> Bool = { _ in false },
                                offers: (_ who: String, _ child: UInt32, _ parent: UInt32) -> Bool = { _, _, _ in true },
                                menus: [UInt32: UInt32] = [:],
                                attachedTo: (UInt32, [UInt32]) -> Set<UInt32>) -> [Action] {
        var actions: [Action] = []
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let parentIDs = Set(parents.keys)
        var claimed: [UInt32: (WindowSnapshot, UInt32)] = [:]
        for (id, r) in records {
            if !r.isMenu, parents[r.parent]?.window != nil, let w = byID[id] { claimed[id] = (w, r.parent) }
        }
        let excluded = parentIDs.union(attached.keys).union(claimed.keys)
        var found: [UInt32: [WindowSnapshot]] = [:]
        for pid in parents.keys.sorted() {
            guard let p = parents[pid], let pw = p.window else { continue }
            let candidates = CompanionRules.candidates(of: pw, among: windows, baseline: p.baseline, excluded: excluded, appActive: p.appActive, isDialog: isDialog)
            found[pid] = candidates
            let unknown = candidates.map(\.id).filter { records[$0] == nil }
            if !unknown.isEmpty {
                for id in attachedTo(pid, unknown) { attached[id] = pid }
            }
        }
        for pid in found.keys.sorted() {
            for c in found[pid] ?? [] where attached[c.id] == nil && claimed[c.id] == nil { claimed[c.id] = (c, pid) }
        }
        attached = attached.filter { byID[$0.key] != nil }
        for (menu, owner) in menus {
            guard let w = byID[menu], let home = home(of: owner, in: parentIDs), parents[home]?.window != nil else { continue }
            if records[menu].map({ $0.parent == home }) ?? true { claimed[menu] = (w, home) }
        }
        for id in records.keys.sorted() where claimed[id] == nil {
            let parentLeft = parents[records[id]?.parent ?? 0] == nil
            misses[id, default: 0] += 1
            if parentLeft || records[id]?.isMenu == true || misses[id, default: 0] >= Self.missesBeforeGone, let a = retire(id) { actions.append(a) }
        }
        for (id, (c, pid)) in claimed.sorted(by: { $0.key < $1.key }) {
            guard let p = parents[pid], let pw = p.window else { continue }
            misses[id] = nil
            retired.removeAll { $0 == id }
            var r = records[id] ?? Record(parent: pid, bounds: c.bounds, parentBounds: pw.bounds, told: [], declined: [], isMenu: menus[id] != nil)
            let moved = r.bounds != c.bounds || r.parentBounds != pw.bounds
            r.bounds = c.bounds
            r.parentBounds = pw.bounds
            let viewers = p.viewers.filter { offers($0, id, pid) }
            r.told.formIntersection(viewers)
            r.declined.formIntersection(p.viewers)
            let m = CompanionRules.message(child: c, parent: pw.bounds, parentID: pid)
            for v in viewers.sorted() where !r.declined.contains(v) && (moved || !r.told.contains(v)) {
                actions.append(.announce(m, to: v))
                r.told.insert(v)
            }
            records[id] = r
        }
        return actions
    }

    public mutating func removeAll() -> [Action] {
        let out = records.keys.sorted().compactMap { retire($0) }
        attached.removeAll()
        return out
    }
}
