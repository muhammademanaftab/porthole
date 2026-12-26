import AppKit
import PortholeCore

enum WindowParents {
    private struct Calls {
        typealias Connection = @convention(c) () -> Int32
        typealias Query = @convention(c) (Int32, CFArray, Int32) -> Unmanaged<CFTypeRef>?
        typealias Copy = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
        typealias Advance = @convention(c) (CFTypeRef) -> Bool
        typealias Number = @convention(c) (CFTypeRef) -> UInt32

        let connection: Connection
        let query: Query
        let copy: Copy
        let advance: Advance
        let window: Number
        let parent: Number

        init?() {
            func symbol<T>(_ name: String, _ type: T.Type) -> T? {
                dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
            }
            guard let connection = symbol("SLSMainConnectionID", Connection.self), let query = symbol("SLSWindowQueryWindows", Query.self),
                  let copy = symbol("SLSWindowQueryResultCopyWindows", Copy.self), let advance = symbol("SLSWindowIteratorAdvance", Advance.self),
                  let window = symbol("SLSWindowIteratorGetWindowID", Number.self),
                  let parent = symbol("SLSWindowIteratorGetParentID", Number.self) else { return nil }
            self.connection = connection; self.query = query; self.copy = copy; self.advance = advance; self.window = window; self.parent = parent
        }
    }

    private static let calls = Calls()

    static func of(_ ids: [UInt32]) -> [UInt32: UInt32] {
        guard let calls, !ids.isEmpty,
              let result = calls.query(calls.connection(), ids.map { NSNumber(value: $0) } as CFArray, Int32(ids.count))?.takeRetainedValue(),
              let windows = calls.copy(result)?.takeRetainedValue() else { return [:] }
        var parents: [UInt32: UInt32] = [:]
        withExtendedLifetime(result) {
            while calls.advance(windows) {
                let parent = calls.parent(windows)
                if parent != 0 { parents[calls.window(windows)] = parent }
            }
        }
        return parents
    }

    static func tree(_ windows: [WindowSnapshot]) -> WindowTree {
        WindowTree(onScreen: windows, parents: of) { id in
            guard var window = windowSnapshot(id) else { return nil }
            window.bundle = NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier
            return window
        }
    }
}
