import AppKit
import PortholeCore

@MainActor
enum AppIcons {
    private static var cache: [String: Data] = [:]

    static func png(forWindow id: UInt32) -> Data? {
        guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let w = info.first.flatMap(WindowSnapshot.init(cgInfo:)), let app = NSRunningApplication(processIdentifier: w.pid),
              WindowFilter.isShareable(layer: w.layer, size: w.bounds.size, owner: WindowOwner(pid: w.pid, bundle: app.bundleIdentifier ?? ""),
                                       myPID: ProcessInfo.processInfo.processIdentifier, myBundle: Bundle.main.bundleIdentifier),
              let url = app.bundleURL else { return nil }
        if let hit = cache[url.path] { return hit }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        var rect = CGRect(x: 0, y: 0, width: AppIcon.pixels, height: AppIcon.pixels)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let png = AppIcon.png(from: cg), AppIcon.isAcceptable(png) else { return nil }
        cache[url.path] = png
        return png
    }
}
