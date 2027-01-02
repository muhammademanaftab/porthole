import AppKit

typealias Connection = @convention(c) () -> Int32
typealias Query = @convention(c) (Int32, CFArray, Int32) -> Unmanaged<CFTypeRef>?
typealias Copy = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
typealias Advance = @convention(c) (CFTypeRef) -> Bool
typealias Number = @convention(c) (CFTypeRef) -> UInt32
func symbol<T>(_ name: String, _ type: T.Type) -> T { unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), name), to: type) }

let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
var parents: [UInt32: UInt32] = [:]
let ids = list.compactMap { $0["kCGWindowNumber"] as? UInt32 }
if let r = symbol("SLSWindowQueryWindows", Query.self)(symbol("SLSMainConnectionID", Connection.self)(), ids.map { NSNumber(value: $0) } as CFArray, Int32(ids.count))?.takeRetainedValue(),
   let w = symbol("SLSWindowQueryResultCopyWindows", Copy.self)(r)?.takeRetainedValue() {
    while symbol("SLSWindowIteratorAdvance", Advance.self)(w) {
        parents[symbol("SLSWindowIteratorGetWindowID", Number.self)(w)] = symbol("SLSWindowIteratorGetParentID", Number.self)(w)
    }
}
for w in list {
    let id = w["kCGWindowNumber"] as? UInt32 ?? 0, b = w["kCGWindowBounds"] as? [String: Double] ?? [:]
    print("window \(id) layer \(w["kCGWindowLayer"] ?? "") parent \(parents[id] ?? 0) \(w["kCGWindowOwnerName"] ?? "") \"\(w["kCGWindowName"] ?? "")\" \(Int(b["X"] ?? 0)),\(Int(b["Y"] ?? 0)) \(Int(b["Width"] ?? 0))x\(Int(b["Height"] ?? 0))")
}
print("menu layer \(CGWindowLevelForKey(.popUpMenuWindow))")
