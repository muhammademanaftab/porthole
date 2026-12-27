import AppKit

public enum GuestKeys {
    static let space: UInt16 = 49
    static let tab: UInt16 = 48
    static let escape: UInt16 = 53
    static let arrows: Set<UInt16> = [123, 124, 125, 126]
    static let digits: Set<UInt16> = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
    static let functionKeys: Set<UInt16> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
    static let systemKeys: Set<UInt16> = [63, 127, 129, 130, 131, 144, 145, 160, 176, 177, 178, 179]
    static let q: UInt16 = 12
    static let d: UInt16 = 2
    static let v: UInt16 = 9
    static let slash: UInt16 = 44
    static let backticks: Set<UInt16> = [10, 50]
    static let insert: UInt16 = 114

    public static func isSystemShortcut(code: UInt16, character: String?, shifted: String?, mods: Modifiers) -> Bool {
        if systemKeys.contains(code) { return true }
        let command = mods.contains(.command), control = mods.contains(.control), option = mods.contains(.option), shift = mods.contains(.shift)
        let typed = Set([character, shift ? shifted : nil].compactMap { $0?.lowercased() })
        if code == space && (command || control) { return true }
        if code == tab && command { return true }
        if code == escape && command && option { return true }
        if arrows.contains(code) && control { return true }
        if digits.contains(code) && control { return true }
        if digits.contains(code) && command && shift { return true }
        if functionKeys.contains(code) && (control || command) { return true }
        if code == 103 || code == 111 { return true }
        if (code == q || typed.contains("q")) && command && (control || shift) { return true }
        if (code == d || typed.contains("d")) && command && option { return true }
        if (code == slash || !typed.isDisjoint(with: ["/", "?"])) && command && shift { return true }
        if (backticks.contains(code) || typed.contains("`")) && command { return true }
        return false
    }

    public static func isPaste(code: UInt16, character: String?, mods: Modifiers) -> Bool {
        if code == insert { return mods.contains(.shift) }
        guard mods.contains(.command) || mods.contains(.control) else { return false }
        return code == v || character?.lowercased() == "v"
    }

    public static func character(for code: UInt16, with mods: NSEvent.ModifierFlags = .command) -> String? {
        guard !Modifiers.flagKeyCodes.contains(code) else { return nil }
        return CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true).flatMap(NSEvent.init(cgEvent:))?.characters(byApplyingModifiers: mods)
    }

    public static func foreignMenu(in tree: WindowTree, window: UInt32, family: Set<UInt32>) -> Bool {
        tree.windows.contains { menu in
            guard menu.layer == GuestPointer.menuLayer, menu.bounds.width >= CompanionRules.minSize.width,
                  menu.bounds.height >= CompanionRules.minSize.height else { return false }
            guard let opener = tree.opener(of: menu.id) else { return true }
            return opener != window && !family.contains(opener)
        }
    }

    public static func mayType(frontmostPID: Int32?, focusedWindow: UInt32?, focusedElementPID: Int32?, inPanelService: Bool = false,
                               window: UInt32, owner: Int32, family: [UInt32: Int32]) -> Bool {
        guard frontmostPID == owner, let focusedWindow, focusedWindow == window || family[focusedWindow] != nil else { return false }
        guard let focusedElementPID else { return true }
        return focusedElementPID == owner || family.values.contains(focusedElementPID) || (inPanelService && family[focusedWindow] != nil)
    }
}

public struct GuestClipboard: Equatable, Sendable {
    private var from: String?
    private var changeCount = 0

    public init() {}

    public mutating func received(from who: String, changeCount: Int) {
        from = who
        self.changeCount = changeCount
    }

    public func mayPaste(_ who: String, changeCount: Int) -> Bool {
        from == who && self.changeCount == changeCount
    }
}
