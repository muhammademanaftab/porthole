import CoreGraphics
import Foundation

public struct MenuStep: Equatable, Sendable {
    public var role: String?
    public var window: UInt32?
    public var bounds: CGRect?

    public init(role: String?, window: UInt32? = nil, bounds: CGRect? = nil) {
        self.role = role; self.window = window; self.bounds = bounds
    }

    public var isWindow: Bool { role.map(MenuOwner.windowRoles.contains) ?? false }
}

public enum MenuOwner {
    public static let answerTime: Double = 0.25
    public static let longestTrust: Double = 0.3
    public static let longestPath = 48
    static let windowRoles: Set<String> = ["AXWindow", "AXSheet", "AXDrawer", "AXPopover"]
    static let menuBarRoles: Set<String> = ["AXMenuBar", "AXMenuBarItem"]
    static let slack: CGFloat = 1

    public static func window(of menu: WindowSnapshot, path: [MenuStep], lookup: (UInt32) -> WindowSnapshot?) -> UInt32? {
        guard let bounds = path.first(where: { $0.role == "AXMenu" })?.bounds, same(bounds, menu.bounds),
              path.allSatisfy({ step in step.role.map { !menuBarRoles.contains($0) } ?? false }),
              let last = path.last, last.isWindow, let id = last.window, let window = lookup(id), window.pid == menu.pid, window.layer != GuestPointer.menuLayer else { return nil }
        return id
    }

    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= slack && abs(a.minY - b.minY) <= slack && abs(a.width - b.width) <= slack && abs(a.height - b.height) <= slack
    }
}

public struct MenuOwners: Equatable, Sendable {
    private struct Answer: Equatable, Sendable {
        var bounds: CGRect
        var owner: UInt32?
        var at: Double
        var pace = GuestPace()
    }

    private var answers: [UInt32: Answer] = [:]

    public init() {}

    public mutating func owner(of menu: WindowSnapshot, now: () -> Double, trust: Double = MenuOwner.longestTrust, ask: () -> UInt32?) -> UInt32? {
        let start = now()
        answers = answers.filter { !$0.value.pace.mayWork(now: start) }
        if let known = answers[menu.id], known.bounds == menu.bounds { return start - known.at <= trust ? known.owner : nil }
        let owner = ask()
        var answer = Answer(bounds: menu.bounds, owner: owner, at: now())
        answer.pace.worked(from: start, to: answer.at)
        answers[menu.id] = answer
        return owner
    }
}
