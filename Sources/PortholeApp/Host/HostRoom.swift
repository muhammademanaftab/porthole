import AppKit
import LiveKit
import PortholeCore
import ScreenCaptureKit

@MainActor
final class HostRoom: NSObject, RoomDelegate {
    let room = Room()
    let input = InputInjector()
    let stage = Stage()
    let audio = AppAudio()
    var sessions: [UInt32: WindowSession] = [:]
    let starting = StartGate<UInt32>()
    var registry = SessionRegistry()
    var viewerPrefs: [UInt32: [String: StreamPrefs]] = [:]
    private var url = ""
    private var makeToken: (() -> String)?
    private var reconnecting = false
    private var clip = ClipboardSync(changeCount: NSPasteboard.general.changeCount)
    private var clipTimer: Timer?
    private var guestClipboard = GuestClipboard()
    private var lockWarnedAt: [String: Date] = [:]
    private var prepared = false
    private var thumbTasks: [String: Task<Void, Never>] = [:]
    private var thumbAskedAt: [String: Date] = [:]
    private var thumbTaskIDs: [String: UUID] = [:]
    var shared: [UInt32: WindowInfo] = [:]
    private var tracker = CompanionTracker()
    private var guestFamilies = GuestFamilies()
    private var guestPaces: [UInt32: GuestPace] = [:]
    private var listingPace = GuestPace()
    private var baselines: [UInt32: Set<UInt32>] = [:]
    private var companionTimer: Timer?
    private var resizes = LatestWins<UInt32, ResizeJob>()
    let wholeMac = WholeMacState()
    var unlockLimiter = UnlockLimiter.load(in: HostConfig.directory) {
        didSet { if unlockLimiter != oldValue { unlockLimiter.save(in: HostConfig.directory) } }
    }

    struct ResizeJob: Sendable {
        var message: Message
        var who: String
    }
    var companionsEnabled: () -> Bool = { true }
    var onChange: (() -> Void)?
    var accepts: (String) -> Bool = { _ in false }
    var onRestart: ((String, Bool) -> String?)?
    var guestLink: ((String) -> ShareLink?)?
    var guestWindowMatches: (ShareLink) -> Bool = { _ in false }
    var guestControlSwitch: () -> Bool = { false }
    var shareLinksExist: () -> Bool = { false }
    var recentlyUnpaired: () -> Bool = { false }
    var onGuestAsk: ((String, ShareLink) -> Void)?
    var onGuestRefused: ((String) -> Void)?
    var onGuestsChanged: (() -> Void)?
    private(set) var controlling: Set<String> = []
    private(set) var asking: [String: ShareLink] = [:]
    private var guestsSeen: Set<String> = []
    private var guestRequests = GuestRequestLimit()
    private var guestListing: (at: Double, windows: Task<[WindowInfo], Error>)?
    private var guestLookup: (at: Double, windows: Task<[SCWindow], Error>)?
    private var trackSender = TrackPlanSender()
    private var trackRetry: Task<Void, Never>?
    private(set) var isConnected = false

    var openWindowCount: Int { parentIDs.count }

    private var parentIDs: [UInt32] { sessions.keys.filter { tracker.parent(of: $0) == nil && (shared[$0] != nil || !tracker.wasCompanion($0)) }.sorted() }

    var sharedWindows: [(info: WindowInfo, viewers: Int)] {
        WindowFilter.sortedForPicker(parentIDs.compactMap { shared[$0] }).map { ($0, registry.viewers[$0.id]?.count ?? 0) }
    }

    func connect(url: String, makeToken: @escaping () -> String) async throws {
        self.url = url
        self.makeToken = makeToken
        guard !prepared else { try await join(); return }
        prepared = true
        room.add(delegate: self)
        input.guestMayPaste = { [weak self] who in self?.guestClipboard.mayPaste(who, changeCount: NSPasteboard.general.changeCount) ?? false }
        input.guestRefused = { [weak self] who, what in self?.noteRefused(who, what) }
        AppAudio.prepare()
        try await room.registerTextStreamHandler(for: clipboardTopic) { [weak self] reader, identity in
            let who = identity.stringValue
            guard await self?.mayReadClipboard(from: who) == true else { return }
            let text = try? await ClipboardSync.collect(reader, declaredBytes: reader.info.totalLength)
            await self?.clipboardRead(from: who)
            guard let text else {
                Log.info("clipboard: dropped an oversized or broken stream from \(who)", .trust)
                return
            }
            await self?.clipboardReceived(text, from: who)
        }
        clipTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollClipboard() }
        }
        let companions = Timer(timeInterval: CompanionRules.pollSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollCompanions() }
        }
        RunLoop.main.add(companions, forMode: .common)
        companionTimer = companions
        try await join()
    }

    private func pollClipboard() {
        let pb = NSPasteboard.general
        guard let text = clip.outgoing(changeCount: pb.changeCount, types: { pb.types?.map(\.rawValue) ?? [] },
                                       text: { pb.string(forType: .string) }) else { return }
        let to = registry.clipboardReceivers(accepts: accepts)
        guard !to.isEmpty else { return }
        Log.info("clipboard: sending \(text.utf8.count) bytes to \(to.count) viewer(s)")
        let opts = StreamTextOptions(topic: clipboardTopic, destinationIdentities: to.map { Participant.Identity(from: $0) })
        Task { do { _ = try await room.localParticipant.sendText(text, options: opts) } catch {
            Log.info("clipboard send failed: \(error.localizedDescription)")
        } }
    }

    private func mayPaste(_ who: String) -> Bool {
        guard accepts(who), registry.activeViewers.contains(who) else { return false }
        if GuestIdentity.isGuest(who) {
            guard let link = guestLink?(who), GuestAccess.allows(.clipboardFromGuest, link: link, controlling: controlling.contains(who)) else {
                noteRefused(who, "clipboard text (view only)")
                return false
            }
        }
        return true
    }

    private func mayReadClipboard(from who: String) -> Bool {
        guard mayPaste(who) else { return false }
        guard GuestIdentity.isGuest(who), !guestRequests.mayReadClipboard(from: who, now: ProcessInfo.processInfo.systemUptime) else { return true }
        noteRefused(who, "clipboard text (too much of it)")
        return false
    }

    private func clipboardRead(from who: String) { guestRequests.clipboardRead(from: who) }

    private func clipboardReceived(_ text: String, from who: String) {
        guard mayPaste(who), clip.incoming(text) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        clip.applied(changeCount: pb.changeCount)
        guestClipboard.received(from: who, changeCount: pb.changeCount)
        Log.info("clipboard: received \(text.utf8.count) bytes from \(who)")
    }

    private func join() async throws {
        let opts = RoomOptions(adaptiveStream: false, dynacast: true, suspendLocalVideoTracksInBackground: false)
        try await room.connect(url: url, token: makeToken?() ?? "", roomOptions: opts)
        isConnected = true
        trackSender = TrackPlanSender()
        onChange?()
        await updateTrackPermissions()
    }

    private func rejoin() async {
        guard !reconnecting else { return }
        reconnecting = true
        defer { reconnecting = false }
        await audio.removeAll(in: room)
        for id in registry.reset() {
            if let session = sessions.removeValue(forKey: id) { await session.stop(in: room) }
        }
        viewerPrefs.removeAll()
        _ = tracker.removeAll()
        guestFamilies = GuestFamilies()
        baselines.removeAll()
        stage.unparkAll()
        stage.becameEmpty()
        input.releaseHeld()
        wholeMacReset()
        onChange?()
        var delay: UInt64 = 1
        while true {
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            do {
                try await join()
                Log.info("host rejoined the room")
                return
            } catch {
                Log.info("rejoin failed: \(error.localizedDescription)")
                delay = nextBackoff(delay)
            }
        }
    }

    nonisolated func room(_ room: Room, participant: RemoteParticipant?, didReceiveData data: Data,
                          forTopic topic: String, encryptionType: EncryptionType) {
        guard topic == portholeTopic, let m = Message.decode(data),
              let who = participant?.identity?.stringValue else { return }
        Task { @MainActor in
            guard self.accepts(who) else { return }
            await self.handle(m, from: who)
        }
    }

    nonisolated func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        let who = participant.identity?.stringValue ?? "?"
        Log.info("viewer joined: \(who)")
        Task { @MainActor in
            await self.updateTrackPermissions()
            if GuestIdentity.isGuest(who), self.guestLink?(who) == nil {
                Log.info("guest \(who) has no live share link; disconnecting it", .trust)
                self.onGuestRefused?(who)
            }
        }
    }

    nonisolated func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) {
        guard let who = participant.identity?.stringValue else { return }
        Task { @MainActor in
            Log.info("viewer left: \(who)")
            self.thumbTasks.removeValue(forKey: who)?.cancel()
            self.thumbAskedAt[who] = nil
            self.thumbTaskIDs[who] = nil
            self.lockWarnedAt[who] = nil
            self.input.releaseHeld(by: who)
            self.wholeMacViewerLeft(who)
            for id in self.viewerPrefs.keys { self.viewerPrefs[id]?[who] = nil }
            for id in self.registry.releaseAll(by: who) { await self.stopSession(id) }
            self.applyPrefs()
            if GuestIdentity.isGuest(who) {
                self.controlling.remove(who)
                self.asking[who] = nil
                self.guestsSeen.remove(who)
                self.guestRequests.left(who)
                self.onGuestsChanged?()
            }
            await self.updateTrackPermissions()
        }
    }

    nonisolated func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
        Log.info("host left the room: \(error?.localizedDescription ?? "no error")")
        Task { @MainActor in
            self.isConnected = false
            self.onChange?()
            await self.rejoin()
        }
    }

    private func handle(_ m: Message, from who: String) async {
        let isGuest = GuestIdentity.isGuest(who)
        if isGuest, !guestRequests.allows(m.t, from: who, now: ProcessInfo.processInfo.systemUptime, release: input.isRelease(m, from: who),
                                           units: m.s?.utf16.count ?? 0) { return }
        if m.t != .mouse, m.t != .key, !isGuest || guestRequests.mayLog(who, now: ProcessInfo.processInfo.systemUptime) {
            Log.info("\(m.t.rawValue) from \(who)")
        } else {
            Log.debug("\(m.t.rawValue) from \(who) win \(m.win ?? 0)")
        }
        var guest: ShareLink?
        if isGuest {
            guard let link = guestLink?(who) else {
                noteRefused(who, "\(m.t.rawValue); its share link expired or was revoked, so it is disconnected")
                onGuestRefused?(who)
                return
            }
            guest = link
            await noteGuest(who, link)
            guard let request = GuestAccess.request(for: m, parent: guestParent),
                  GuestAccess.allows(request, link: link, controlling: controlling.contains(who)) else {
                noteRefused(who, "\(m.t.rawValue)\(m.win.map { " for window \($0)" } ?? "") (link \(link.id), \(controlling.contains(who) ? "controlling" : "view only"))")
                if m.t == .open {
                    var reply = Message(.error); reply.win = m.win; reply.msg = "This link doesn't share that window."
                    await send(reply, to: who)
                }
                return
            }
            if m.t == .ask { await guestAsked(who, link); return }
        }
        switch m.t {
        case .list:
            var reply = Message(.windows)
            do {
                let windows = try await guest == nil ? listWindows() : listWindowsForGuests()
                reply.list = guest.map { guestWindowMatches($0) ? GuestAccess.visible(windows, link: $0) : [] } ?? (screenEntries(for: who) + windows)
                if windows.isEmpty, Session.isScreenLocked {
                    Log.info("screen is locked; no windows to list")
                    var warn = Message(.error); warn.msg = Session.lockedListMessage
                    await send(warn, to: who)
                }
            } catch {
                Log.info("listing windows failed: \(error.localizedDescription)")
                reply = Message(.error); reply.msg = "Can't list windows: \(error.localizedDescription). Check Screen Recording permission."
            }
            await send(reply, to: who)
        case .open:
            guard let id = m.win else { return }
            if let guest, !guestWindowMatches(guest) {
                Log.info("guest \(who): window \(guest.window ?? 0) belongs to another app now or is gone; not opening it", .trust)
                var reply = Message(.error); reply.win = id; reply.msg = "The window this link was made for is gone. Ask for a new link."
                await send(reply, to: who)
                return
            }
            let screen = StageLayout.screenSize(width: m.sw, height: m.sh)
            if WholeMac.isScreen(id) { await openScreen(id, by: who, screen: screen, prefs: StreamPrefs(open: m)); return }
            await open(id, by: who, named: guest.map { GuestAccess.covers($0, win: id, parent: nil) } ?? false, screen: screen, prefs: StreamPrefs(open: m))
        case .close:
            guard let id = m.win else { return }
            await release(id, by: who)
        case .icon:
            guard let id = m.win else { return }
            await sendIcon(id, to: who)
        case .thumb:
            sendThumbnails(to: who)
        case .key, .text, .mouse, .scroll, .resize:
            if UnlockPolicy.dropsInput(m.t, running: unlockLimiter.running) {
                Log.debug("input: dropped \(m.t.rawValue) from \(who) while typing into the lock screen")
                return
            }
            guard let id = m.win, registry.acceptsInput(id, from: who) else { return }
            if WholeMac.isScreen(id) { screenInput(m, id, from: who); return }
            var windows: GuestWindows?
            if guest != nil {
                guard let home = guestHome(of: id) else { return }
                windows = GuestWindows(window: home, family: { [weak self] in self?.guestFamilies.members(of: home) ?? [] },
                                       refresh: { [weak self] in self?.refreshGuestFamily(of: home) ?? false })
            }
            input.handle(m, from: who, guest: windows)
            sessions[id]?.noteInput()
            await warnIfLocked(who)
            if m.t == .resize {
                guard resizes.offer(id, ResizeJob(message: m, who: who)) else { return }
                while let job = resizes.next(id) {
                    guard registry.acceptsInput(id, from: job.who) else { continue }
                    let resize = {
                        if self.tracker.parent(of: id) == nil { self.stage.rememberSize(id) }
                        return self.input.resize(job.message, limit: GuestIdentity.isGuest(job.who) ? GuestRequestLimit.longestSide : .infinity)
                    }
                    if let r = GuestIdentity.isGuest(job.who) ? input.unlessSlow(id, resize) : resize(), PortalSizing.hostShouldReply(asked: r.asked, actual: r.actual) {
                        var reply = Message(.sized)
                        reply.win = id; reply.w = r.actual.width; reply.h = r.actual.height
                        reply.aw = r.asked.width; reply.ah = r.asked.height
                        await send(reply, to: job.who)
                    }
                    sessions[id]?.followSizeSoon()
                    await Task.yield()
                }
            }
        case .unlock:
            await unlockRequested(m, from: who)
        case .restart:
            let refusal = onRestart.map { $0(who, registry.activeViewers.contains(who)) } ?? "This host can't restart itself."
            guard let refusal else { return }
            var reply = Message(.error); reply.msg = refusal
            await send(reply, to: who)
        default:
            break
        }
    }

    private func noteRefused(_ who: String, _ what: String) {
        guard guestRequests.mayLog(who, now: ProcessInfo.processInfo.systemUptime) else { return }
        Log.info("guest \(who): dropped \(what)", .trust)
    }

    private func listWindows() async throws -> [WindowInfo] {
        Power.wakeDisplay()
        return try await WindowCatalog.list()
    }

    private func listWindowsForGuests() async throws -> [WindowInfo] {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = guestListing, now - last.at < GuestRequestLimit.interval { return try await last.windows.value }
        let windows = Task { try await listWindows() }
        guestListing = (now, windows)
        return try await windows.value
    }

    private func shareableForGuests() async throws -> [SCWindow] {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = guestLookup, now - last.at < GuestRequestLimit.interval { return try await last.windows.value }
        let windows = Task { try await WindowCatalog.shareable(onScreenOnly: false) }
        guestLookup = (now, windows)
        return try await windows.value
    }

    private func findWindow(_ id: UInt32, for who: String, offered: Bool) async -> SCWindow? {
        if offered { return try? await WindowCatalog.window(id: id) }
        let windows = try? await GuestIdentity.isGuest(who) ? shareableForGuests() : WindowCatalog.shareable(onScreenOnly: false)
        return windows?.first { $0.windowID == id }
    }

    private func guestParent(of child: UInt32) -> UInt32? {
        tracker.parent(of: child).flatMap { guestFamilies.has(child, of: $0) ? $0 : nil }
    }

    private func guestHome(of id: UInt32) -> UInt32? {
        windowSnapshot(id)?.layer == GuestPointer.menuLayer ? guestParent(of: id) : id
    }

    private func open(_ id: UInt32, by who: String, named: Bool, screen: CGSize?, prefs: StreamPrefs) async {
        let parentOfCompanion = tracker.parent(of: id)
        let companion = parentOfCompanion != nil
        let offered = parentOfCompanion.map { tracker.mayOpen(id, by: who, parentViewers: registry.viewers[$0] ?? []) } ?? false
        guard !companion || offered || named else { return }
        if tracker.wasCompanion(id), !named {
            var reply = Message(.error); reply.win = id; reply.msg = "That dialog has closed."
            await send(reply, to: who)
            return
        }
        let opened = registry.live.contains(id) || registry.starting.contains(id)
        let found = opened ? nil : await findWindow(id, for: who, offered: offered)
        guard opened || (found != nil && !(companion && CompanionRules.isBlocked(found?.owningApplication?.bundleIdentifier))) else {
            var reply = Message(.error); reply.win = id; reply.msg = "That window can't be shared."
            await send(reply, to: who)
            return
        }
        viewerPrefs[id, default: [:]][who] = prefs
        do {
            switch registry.beginOpen(id, by: who) {
            case .alreadyLive:
                applyPrefs()
            case .waitForStart:
                try await starting.wait(id)
            case .start:
                let session = WindowSession(windowID: id, prefs: sharedPrefs(id, adding: id))
                let stage = stage, room = room
                let task = starting.begin(id) { @MainActor in
                    if !companion, await stage.leaveFullscreen(id) {
                        await stage.ensure(screenPoints: screen)
                        await stage.park(id)
                    }
                    try await session.start(in: room)
                }
                do { try await task.value } catch {
                    starting.finish(id)
                    registry.startFailed(id)
                    await session.stop(in: room)
                    stage.unpark(id)
                    if sessions.isEmpty { stage.becameEmpty() }
                    throw error
                }
                starting.finish(id)
                guard registry.startSucceeded(id) else {
                    viewerPrefs[id] = nil
                    await session.stop(in: room)
                    stage.unpark(id)
                    if sessions.isEmpty { stage.becameEmpty() }
                    return
                }
                if companion && tracker.parent(of: id) == nil {
                    let told = registry.windowClosed(id) ?? []
                    viewerPrefs[id] = nil
                    await session.stop(in: room)
                    if sessions.isEmpty { stage.becameEmpty() }
                    var reply = Message(.error); reply.win = id; reply.msg = "That dialog has closed."
                    for v in told.union([who]).sorted() { await send(reply, to: v) }
                    return
                }
                session.onClosed = { [weak self] in Task { await self?.windowClosed(id) } }
                sessions[id] = session
                if !companion || named {
                    let attached = session.pid.map { AXWindows.attachedWindowIDs(parent: id, pid: $0) } ?? []
                    baselines[id] = WindowParents.tree(Self.onScreenWindows()).ids.subtracting(attached)
                }
                if !companion, let found { shared[id] = WindowInfo(id: id, app: found.owningApplication?.applicationName ?? "", title: found.title ?? "",
                                        bundle: found.owningApplication?.bundleIdentifier, w: found.frame.width, h: found.frame.height) }
                applyPrefs()
                onChange?()
                if !companion, let pid = session.pid { await audio.add(window: id, pid: pid, in: room) }
            }
            guard registry.shouldReply(id, to: who) else { return }
            var reply = Message(.opened)
            reply.win = id
            reply.track = Message.trackName(for: id)
            if !companion {
                await audio.settled()
                if audio.isLive { reply.audio = Message.audioTrackName }
            }
            if let live = LiveWindow.lookup(id) { reply.w = live.bounds.width; reply.h = live.bounds.height }
            await updateTrackPermissions()
            await send(reply, to: who)
            await warnIfLocked(who)
        } catch {
            registry.openFailed(id, by: who)
            viewerPrefs[id]?[who] = nil
            if viewerPrefs[id]?.isEmpty == true { viewerPrefs[id] = nil }
            var reply = Message(.error); reply.win = id; reply.msg = error.localizedDescription
            await send(reply, to: who)
        }
    }

    private func release(_ id: UInt32, by who: String) async {
        input.releaseHeld(by: who, window: id)
        viewerPrefs[id]?[who] = nil
        tracker.release(id, by: who)
        tracker.parentReleased(id, by: who)
        if registry.release(id, by: who) { await stopSession(id) }
        applyPrefs()
    }

    func sharedPrefs(_ id: UInt32, adding extra: UInt32? = nil) -> StreamPrefs {
        var live = Set(sessions.keys).union(starting.keys).filter { tracker.parent(of: $0) == nil || $0 == id }
        if let extra { live.insert(extra) }
        let viewers = (viewerPrefs[id] ?? [:]).sorted { $0.key < $1.key }.map(\.value)
        return StreamPrefs.combined(viewers, onlySharedWindow: live == [id])
    }

    func applyPrefs() {
        for (id, session) in sessions { session.update(prefs: sharedPrefs(id)) }
    }

    private func stopSession(_ id: UInt32) async {
        viewerPrefs[id] = nil
        guard let session = sessions.removeValue(forKey: id) else { return }
        input.forget(id)
        shared[id] = nil
        baselines[id] = nil
        await audio.remove(window: id, in: room)
        await session.stop(in: room)
        stage.unpark(id)
        if sessions.isEmpty { stage.becameEmpty() }
        applyPrefs()
        onChange?()
        await updateTrackPermissions()
    }

    func windowClosed(_ id: UInt32) async {
        guard let who = registry.windowClosed(id), let session = sessions.removeValue(forKey: id) else { return }
        viewerPrefs[id] = nil
        input.forget(id)
        shared[id] = nil
        baselines[id] = nil
        await audio.remove(window: id, in: room)
        await session.stop(in: room)
        stage.unpark(id)
        if sessions.isEmpty { stage.becameEmpty() }
        applyPrefs()
        var m = Message(.closed); m.win = id
        for v in who { await send(m, to: v) }
        onChange?()
    }

    static func onScreenWindows() -> [WindowSnapshot] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return info.compactMap(WindowSnapshot.init(cgInfo:))
    }

    private static func onScreenWindowsWithBundles() -> [WindowSnapshot] {
        var bundles: [Int32: String?] = [:]
        return onScreenWindows().map { w in
            var w = w
            if bundles[w.pid] == nil { bundles[w.pid] = .some(NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier) }
            w.bundle = bundles[w.pid] ?? nil
            return w
        }
    }

    private func pollCompanions() {
        input.releaseKeysWithoutKeyboard(of: GuestIdentity.isGuest, home: guestHome, family: guestFamilies.members)
        let parents = parentIDs.filter { registry.live.contains($0) }
        let withGuests = registry.live.filter { registry.viewers[$0]?.contains(where: GuestIdentity.isGuest) == true }
        let enabled = companionsEnabled()
        guard !parents.isEmpty, enabled || !withGuests.isEmpty else {
            guestFamilies = GuestFamilies()
            let actions = tracker.removeAll()
            if !actions.isEmpty { Task { await self.apply(actions) } }
            return
        }
        let windows = Self.onScreenWindowsWithBundles()
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let seen = WindowParents.tree(windows)
        input.sawWindows(seen)
        let tree = input.naming(seen, owners: Set((parents + tracker.records.keys).compactMap { byID[$0]?.pid }))
        let menus = tree.separateMenus
        let familiesBefore = guestFamilies
        guestPaces = guestPaces.filter { withGuests.contains($0.key) }
        if withGuests.isEmpty { guestFamilies = GuestFamilies() } else {
            guestFamilies.set(menus: menus)
            guestFamilies.keep(parents: withGuests, onScreen: tree.ids)
            for p in withGuests { if let w = byID[p] { findGuestFamily(of: w, in: tree, appActive: w.pid == front) } }
        }
        var actions: [CompanionTracker.Action] = []
        if enabled {
            var open: [UInt32: CompanionTracker.Parent] = [:]
            for p in parents {
                open[p] = CompanionTracker.Parent(window: byID[p], baseline: baselines[p] ?? [], viewers: registry.viewers[p] ?? [],
                                                   appActive: byID[p].map { $0.pid == front } ?? false)
            }
            let families = guestFamilies
            actions = tracker.update(parents: open, windows: windows, isDialog: { AXWindows.isDialog(id: $0.id, pid: $0.pid) },
                                     offers: { who, child, parent in !GuestIdentity.isGuest(who) || families.has(child, of: parent) }, menus: menus) { parent, ids in
                guard let pid = byID[parent]?.pid else { return [] }
                return AXWindows.attachedWindowIDs(parent: parent, pid: pid).intersection(ids)
            }
        } else {
            actions = tracker.removeAll()
        }
        let familiesChanged = guestFamilies != familiesBefore
        guard familiesChanged || !actions.isEmpty else { return }
        Task {
            if familiesChanged { await self.updateTrackPermissions() }
            await self.apply(actions)
        }
    }

    private func refreshGuestFamily(of id: UInt32) -> Bool {
        let start = ProcessInfo.processInfo.systemUptime
        guard listingPace.mayWork(now: start) else { return false }
        let windows = Self.onScreenWindowsWithBundles()
        let tree = WindowParents.tree(windows)
        listingPace.worked(from: start, to: ProcessInfo.processInfo.systemUptime)
        guard let w = windows.first(where: { $0.id == id }) else { return false }
        let before = guestFamilies
        let judged = findGuestFamily(of: w, in: tree, appActive: w.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier)
        if guestFamilies != before { Task { await updateTrackPermissions() } }
        return judged
    }

    @discardableResult
    private func findGuestFamily(of parent: WindowSnapshot, in tree: WindowTree, appActive: Bool) -> Bool {
        guard let baseline = GuestFamily.baseline(of: parent.id, parent: tracker.parent(of: parent.id), in: baselines) else {
            guestFamilies.set([], of: parent.id)
            return false
        }
        let suspects = GuestFamily.suspects(of: parent, in: tree, baseline: baseline)
        let ids = Set(suspects.map(\.id))
        guard !suspects.isEmpty else { guestFamilies.set([], of: parent.id); return true }
        let start = ProcessInfo.processInfo.systemUptime
        guard guestPaces[parent.id, default: GuestPace()].mayWork(now: start) else { return guestFamilies.haveJudged(ids, of: parent.id) }
        let found = AXWindows.family(of: parent.id, pid: parent.pid, suspects: suspects)
        guestPaces[parent.id, default: GuestPace()].worked(from: start, to: ProcessInfo.processInfo.systemUptime)
        guard let found else { guestFamilies.set([], of: parent.id); return false }
        guestFamilies.set(GuestFamily.members(of: parent, in: tree, baseline: baseline, facts: found.facts, attached: found.attached, appActive: appActive),
                          of: parent.id, judged: ids)
        return true
    }

    private func apply(_ actions: [CompanionTracker.Action]) async {
        for a in actions {
            switch a {
            case .announce(let m, let who):
                Log.info("companion: window \(m.win ?? 0) over \(m.of ?? 0) offered to \(who) at \(Int(m.x ?? 0)),\(Int(m.y ?? 0)) \(Int(m.w ?? 0))x\(Int(m.h ?? 0))")
                await send(m, to: who)
            case .gone(let id, let told):
                Log.info("companion: window \(id) gone")
                var viewers = told
                if let v = registry.windowClosed(id) { viewers.formUnion(v) }
                if let session = sessions.removeValue(forKey: id) {
                    viewerPrefs[id] = nil
                    baselines[id] = nil
                    input.forget(id)
                    await session.stop(in: room)
                    if sessions.isEmpty { stage.becameEmpty() }
                    applyPrefs()
                    onChange?()
                }
                var m = Message(.closed); m.win = id
                for v in viewers.sorted() { await send(m, to: v) }
            }
        }
    }

    private func sendThumbnails(to who: String) {
        let now = Date()
        guard WindowThumbnail.shouldServe(lastAsked: thumbAskedAt[who], now: now) else { return }
        thumbAskedAt[who] = now
        thumbTasks[who]?.cancel()
        let token = UUID()
        thumbTaskIDs[who] = token
        let screens = screenThumbTargets(for: who)
        thumbTasks[who] = Task { [weak self] in
            let deliver: (UInt32, Data) async -> Void = { [weak self] id, jpeg in
                guard let self, !Task.isCancelled else { return }
                let opts = StreamByteOptions(topic: thumbTopic, attributes: AppIcon.attributes(win: id),
                                             destinationIdentities: [Participant.Identity(from: who)],
                                             mimeType: "image/jpeg", name: "thumb-\(id).jpg", totalSize: jpeg.count)
                do { _ = try await self.room.localParticipant.sendBytes(jpeg, options: opts) } catch {
                    Log.info("thumbnail send to \(who) failed: \(error.localizedDescription)")
                }
            }
            await Thumbnails.screens(screens, deliver)
            await Thumbnails.each(deliver)
            guard let self, self.thumbTaskIDs[who] == token else { return }
            self.thumbTasks[who] = nil
            self.thumbTaskIDs[who] = nil
        }
    }

    private func sendIcon(_ id: UInt32, to who: String) async {
        guard let png = AppIcons.png(forWindow: id) else { Log.debug("no icon for window \(id)"); return }
        let opts = StreamByteOptions(topic: iconTopic, attributes: AppIcon.attributes(win: id),
                                     destinationIdentities: [Participant.Identity(from: who)],
                                     mimeType: "image/png", name: "icon-\(id).png", totalSize: png.count)
        do { _ = try await room.localParticipant.sendBytes(png, options: opts) } catch {
            Log.info("icon send to \(who) failed: \(error.localizedDescription)")
        }
    }

    private func warnIfLocked(_ who: String) async {
        guard Session.isScreenLocked else { return }
        if let last = lockWarnedAt[who], Date().timeIntervalSince(last) < 15 { return }
        lockWarnedAt[who] = Date()
        Log.info("screen is locked; warning \(who)")
        var m = Message(.error); m.msg = Session.lockedMessage
        await send(m, to: who)
    }

    private func noteGuest(_ who: String, _ link: ShareLink) async {
        guard !guestsSeen.contains(who) else { return }
        guestsSeen.insert(who)
        Log.info("guest \(who) on link \(link.id) (\(link.isPicker ? "picker" : "window \(link.window ?? 0)"), \(link.control ? "control link" : "view-only link"))", .trust)
        if RemoteControlSwitch.controlsAtOnce(link, switchOn: guestControlSwitch()) {
            await setControl(who, true, why: "control link and Allow Remote Control is on")
        } else {
            await sendControlState(who)
        }
        onGuestsChanged?()
    }

    private func guestAsked(_ who: String, _ link: ShareLink) async {
        switch RemoteControlSwitch.answer(ask: link, switchOn: guestControlSwitch(), controlling: controlling.contains(who)) {
        case .alreadyControlling: await sendControlState(who)
        case .granted: await setControl(who, true, why: "asked on a control link, and Allow Remote Control is on")
        case .prompt:
            guard asking[who] == nil else { return }
            Log.info("guest \(who) asks to control (link \(link.id)); waiting for the host", .trust)
            asking[who] = link
            onGuestAsk?(who, link)
            onGuestsChanged?()
        }
    }

    func answerAsk(_ who: String, allow: Bool) {
        Task {
            guard asking.removeValue(forKey: who) != nil else { return }
            if allow { await setControl(who, true, why: "the host allowed it") } else {
                Log.info("guest \(who): the host refused control", .trust)
                var m = Message(.control); m.on = false; m.msg = "The host didn't allow control. You can keep watching."
                await send(m, to: who)
            }
            onGuestsChanged?()
        }
    }

    func setControl(_ who: String, _ on: Bool, why: String) async {
        if on { controlling.insert(who) } else {
            controlling.remove(who)
            input.releaseHeld(by: who)
        }
        asking[who] = nil
        Log.info("guest \(who) \(on ? "may control now" : "is view only now") (\(why))", .trust)
        await sendControlState(who)
        onGuestsChanged?()
    }

    private func sendControlState(_ who: String) async {
        var m = Message(.control); m.on = controlling.contains(who)
        await send(m, to: who)
    }

    func controlSwitchChanged() {
        Task {
            let on = guestControlSwitch()
            for who in guestIdentities {
                guard let link = guestLink?(who) else { continue }
                if on, link.control { await setControl(who, true, why: "Allow Remote Control was turned on") }
                if !on, controlling.contains(who) { await setControl(who, false, why: "Allow Remote Control was turned off") }
            }
        }
    }

    var guestIdentities: [String] {
        room.remoteParticipants.keys.map(\.stringValue).filter(GuestIdentity.isGuest).sorted()
    }

    func updateTrackPermissions() async {
        let participants = room.remoteParticipants.values.compactMap { p -> TrackGrantPlan.Participant? in
            guard let sid = p.sid?.stringValue, let id = p.identity?.stringValue else { return nil }
            return TrackGrantPlan.Participant(sid: sid, identity: id)
        }
        let tracks = room.localParticipant.trackPublications.values.map { TrackGrantPlan.Track(sid: $0.sid.stringValue, name: $0.name) }
        let links = Dictionary(participants.map { p in (p.identity, guestLink?(p.identity).flatMap { guestWindowMatches($0) ? $0 : nil }) }, uniquingKeysWith: { a, _ in a })
        let plan = TrackGrantPlan.make(participants: participants, tracks: tracks, link: { links[$0] ?? nil },
                                       parent: guestParent, sharedParents: Set(parentIDs), closed: shareLinksExist() || recentlyUnpaired(),
                                       accepted: accepts)
        guard trackSender.shouldSend(plan) else { return }
        trackSender.sending(plan)
        let perms = plan.grants.map { ParticipantTrackPermission(participantSid: $0.participantSid, allTracksAllowed: $0.allTracks, allowedTrackSids: $0.trackSids) }
        do {
            try await room.localParticipant.setTrackSubscriptionPermissions(allParticipantsAllowed: plan.allParticipantsAllowed, trackPermissions: perms)
            let guests = plan.grants.filter { !$0.allTracks }
            Log.info(plan.allParticipantsAllowed ? "track permissions: every viewer may subscribe (no share links, no guests)"
                     : "track permissions: \(plan.grants.count - guests.count) viewer(s) see every track, \(guests.count) guest(s) see \(guests.map { String($0.trackSids.count) }.joined(separator: ",")) track(s)", .trust)
        } catch {
            trackSender.failed()
            Log.warn("track permissions update failed: \(error.localizedDescription); retrying in 1 s", .trust)
            trackRetry?.cancel()
            trackRetry = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.updateTrackPermissions()
            }
        }
    }

    func send(_ m: Message, to who: String) async {
        let opts = DataPublishOptions(destinationIdentities: [Participant.Identity(from: who)], topic: portholeTopic, reliable: true)
        do { try await room.localParticipant.publish(data: m.encoded(), options: opts) } catch {
            Log.info("send to \(who) failed: \(error.localizedDescription)")
        }
    }
}
