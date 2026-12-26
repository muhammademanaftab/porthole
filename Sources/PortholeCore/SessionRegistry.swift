import CoreGraphics
import Foundation

public struct SessionRegistry: Sendable {
    public enum OpenStep: Equatable, Sendable { case alreadyLive, waitForStart, start }

    public private(set) var viewers: [UInt32: Set<String>] = [:]
    public private(set) var live: Set<UInt32> = []
    public private(set) var starting: Set<UInt32> = []

    public init() {}

    public var openCount: Int { live.count }

    public var activeViewers: Set<String> {
        live.reduce(into: Set<String>()) { $0.formUnion(viewers[$1] ?? []) }
    }

    public func clipboardReceivers(accepts: (String) -> Bool) -> [String] {
        activeViewers.filter { !GuestIdentity.isGuest($0) && accepts($0) }.sorted()
    }

    public mutating func beginOpen(_ id: UInt32, by who: String) -> OpenStep {
        viewers[id, default: []].insert(who)
        if live.contains(id) { return .alreadyLive }
        if starting.contains(id) { return .waitForStart }
        starting.insert(id)
        return .start
    }

    public mutating func startSucceeded(_ id: UInt32) -> Bool {
        starting.remove(id)
        guard viewers[id]?.isEmpty == false else { viewers[id] = nil; return false }
        live.insert(id)
        return true
    }

    public mutating func startFailed(_ id: UInt32) {
        starting.remove(id)
    }

    public mutating func openFailed(_ id: UInt32, by who: String) {
        viewers[id]?.remove(who)
    }

    public func shouldReply(_ id: UInt32, to who: String) -> Bool {
        viewers[id]?.contains(who) == true
    }

    public mutating func release(_ id: UInt32, by who: String) -> Bool {
        viewers[id]?.remove(who)
        guard viewers[id]?.isEmpty ?? true, live.contains(id) else { return false }
        live.remove(id)
        viewers[id] = nil
        return true
    }

    public mutating func releaseAll(by who: String) -> [UInt32] {
        viewers.keys.sorted().filter { release($0, by: who) }
    }

    public mutating func windowClosed(_ id: UInt32) -> Set<String>? {
        guard live.remove(id) != nil else { return nil }
        return viewers.removeValue(forKey: id) ?? []
    }

    public mutating func reset() -> [UInt32] {
        let ids = live.sorted()
        live.removeAll()
        viewers.removeAll()
        return ids
    }

    public func acceptsInput(_ id: UInt32, from who: String) -> Bool {
        live.contains(id) && viewers[id]?.contains(who) == true
    }
}

public struct StillStarting: LocalizedError, Equatable {
    public init() {}
    public var errorDescription: String? { "The window is still starting. Try again in a moment." }
}

public final class StartGate<Key: Hashable & Sendable>: @unchecked Sendable {
    private var tasks: [Key: Task<Void, Error>] = [:]
    private let lock = NSLock()

    public init() {}

    public var keys: Set<Key> {
        lock.lock(); defer { lock.unlock() }
        return Set(tasks.keys)
    }

    @discardableResult
    public func begin(_ key: Key, _ work: @escaping @Sendable () async throws -> Void) -> Task<Void, Error> {
        let task = Task { try await work() }
        lock.lock(); tasks[key] = task; lock.unlock()
        return task
    }

    private func task(for key: Key) -> Task<Void, Error>? {
        lock.lock(); defer { lock.unlock() }
        return tasks[key]
    }

    public func wait(_ key: Key) async throws {
        guard let task = task(for: key) else { throw StillStarting() }
        try await task.value
    }

    public func finish(_ key: Key) {
        lock.lock(); tasks[key] = nil; lock.unlock()
    }
}

public struct HeldInput: Sendable {
    public enum Item: Hashable, Sendable { case key(UInt16), button(Int) }

    public struct Release: Equatable, Sendable {
        public var item: Item
        public var point: CGPoint

        public init(item: Item, point: CGPoint) { self.item = item; self.point = point }
    }

    public struct Holder: Hashable, Sendable {
        public var who: String
        public var window: UInt32

        public init(who: String, window: UInt32) { self.who = who; self.window = window }
    }

    private struct Press: Hashable, Sendable { var who: String; var item: Item }
    private struct Place: Sendable { var window: UInt32; var point: CGPoint; var mods: Modifiers }
    private var presses: [Press: Place] = [:]

    public init() {}

    public mutating func press(_ item: Item, by who: String, window: UInt32, at point: CGPoint = .zero, mods: Modifiers = []) {
        presses[Press(who: who, item: item)] = Place(window: window, point: point, mods: mods)
    }

    public mutating func move(_ item: Item, by who: String, to point: CGPoint) {
        presses[Press(who: who, item: item)]?.point = point
    }

    public mutating func release(_ item: Item, by who: String) {
        presses[Press(who: who, item: item)] = nil
    }

    public func isHeld(_ item: Item, by who: String) -> Bool { presses[Press(who: who, item: item)] != nil }

    public func point(of item: Item, by who: String) -> CGPoint? { presses[Press(who: who, item: item)]?.point }

    public func window(of item: Item, by who: String) -> UInt32? { presses[Press(who: who, item: item)]?.window }

    public func isRelease(_ m: Message, by who: String) -> Bool {
        let item: Item
        switch m.t {
        case .key:
            guard m.down == false, let code = m.code else { return false }
            item = .key(code)
        case .mouse:
            guard m.kind == .up else { return false }
            item = .button(MouseMapping.number(m))
        default: return false
        }
        return m.win != nil && window(of: item, by: who) == m.win
    }

    public func modifiers(by who: String? = nil) -> Modifiers {
        presses.reduce(into: Modifiers()) { out, held in
            guard who == nil || held.key.who == who, Self.isModifier(held.key.item) else { return }
            out.formUnion(held.value.mods)
        }
    }

    public func modifierFlags(code: UInt16, down: Bool, asked: Modifiers, by who: String) -> Modifiers {
        guard !down else { return asked }
        var left = self
        left.release(.key(code), by: who)
        return asked.intersection(left.modifiers(by: who))
    }

    public var keyHolders: Set<Holder> {
        Set(presses.compactMap { press, place in
            guard case .key = press.item else { return nil }
            return Holder(who: press.who, window: place.window)
        })
    }

    public mutating func drop(by who: String? = nil, window: UInt32? = nil) -> [Release] {
        let gone = presses.filter { (who == nil || $0.key.who == who) && (window == nil || $0.value.window == window) }
        for press in gone.keys { presses[press] = nil }
        let still = Set(presses.keys.map(\.item))
        var points: [Item: CGPoint] = [:]
        for (press, place) in gone where !still.contains(press.item) { points[press.item] = place.point }
        return points.map { Release(item: $0.key, point: $0.value) }.sorted { Self.order($0.item) < Self.order($1.item) }
    }

    private static func isModifier(_ item: Item) -> Bool {
        if case .key(let code) = item { return Modifiers.flagKeyCodes.contains(code) }
        return false
    }

    private static func order(_ item: Item) -> (Int, Int) {
        switch item {
        case .button(let n): return (0, n)
        case .key(let code): return (isModifier(item) ? 2 : 1, Int(code))
        }
    }
}
