import AppKit
import LiveKit
import Network
import PortholeCore

@MainActor
final class ViewerApp: NSObject, NSApplicationDelegate {
    var connection: Connection?
    var picker: PickerWindow?
    var portals: [UInt32: PortalWindow] = [:]
    var pairAgain: Set<String> = []
    var companions: [UInt32: PortalWindow] = [:]
    var dismissedCompanions: [UInt32: UInt32] = [:]
    var clip = ClipboardSync(changeCount: NSPasteboard.general.changeCount)
    var clipTimer: Timer?
    let tiles = TileManager()
    var icons: [UInt32: Data] = [:]
    var muted = !ViewerPrefs.current.playSound
    var muteItem: NSMenuItem?
    var routeItem: NSMenuItem?
    var settingsWindow: SettingsWindow?
    var hosting: HostApp?
    var menuBar: MenuBar?
    let idleBeats = Heartbeats()
    let environment = ProcessInfo.processInfo.environment
    var presenceObservers: [NSObjectProtocol] = []
    var hostName = ""
    var connectWindow: ConnectWindow?
    let discovery = HostDiscovery()
    var openObserver: NSObjectProtocol?
    var pendingRecent: RecentPortal?
    let networkWatch = NWPathMonitor()
    var retryNudge = RetryNudge()
    weak var unlockFrom: NSWindow?
    var unlockStartedAt: Date?
    var mayHost = true
    var sessionEnding = false
    var dockActivated = false

    func applicationDidFinishLaunching(_ note: Notification) {
        setUpMainMenu()
        tiles.onActivate = { [weak self] id in self?.raise(id) }
        tiles.onQuit = { [weak self] id in self?.portals[id]?.close() }
        clipTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollClipboard() }
        }
        if let screen = galleryScreen(Array(CommandLine.arguments.dropFirst()), screens: appGalleryScreens) {
            showGallery(screen)
            return
        }
        let sharing = startRoles()
        listenForOpenRequests()
        watchNetwork()
        RouteFinder.startBrowsingUnlessTailscaleOnly()
        let args = viewerArguments(Array(CommandLine.arguments.dropFirst()))
        if let host = args.host, let pw = args.password {
            connect(host: host, credential: .password(pw))
            return
        }
        if sharing && args.host == nil {
            VLog.info("sharing this Mac: starting in the menu bar; the viewer opens from its menu or the Dock")
            return
        }
        let host = args.host ?? UserDefaults.standard.string(forKey: "host")
        if let host, let (cred, id) = PasswordStore.credential(for: host) {
            connect(host: host, credential: cred, saved: true, hostID: id)
        } else {
            showConnect(address: host, ask: args.host.map { unreadablePairing($0) ?? askText(nil, $0) })
        }
    }

    func watchNetwork() {
        networkWatch.pathUpdateHandler = { [weak self] path in
            let name = path.status == .satisfied ? path.availableInterfaces.map(\.name).joined(separator: " ") : nil
            MainActor.assumeIsolated {
                guard let self, self.retryNudge.network(name, now: Date()) else { return }
                self.connection?.retryUnlessRefused()
            }
        }
        networkWatch.start(queue: .main)
        presenceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.retryNudge.woke(now: Date()) else { return }
                self.connection?.retryUnlessRefused()
            }
        })
    }

    func setUpMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Porthole", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings as () -> Void), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Show Windows on Host", action: #selector(showPicker), keyEquivalent: "0")
        appMenu.addItem(withTitle: "Connect to a Mac…", action: #selector(connectToHost), keyEquivalent: "k")
        let mute = appMenu.addItem(withTitle: "Mute Host Sound", action: #selector(toggleMute(_:)), keyEquivalent: "")
        mute.state = muted ? .on : .off
        muteItem = mute
        appMenu.addItem(withTitle: "Unlock Host\u{2026}", action: #selector(unlockHost), keyEquivalent: "")
        appMenu.addItem(withTitle: "Restart Host…", action: #selector(restartHost), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Porthole", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Porthole", action: #selector(quitApp), keyEquivalent: "q")
        appItem.submenu = appMenu

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let typed = edit.addItem(withTitle: "Paste as Keystrokes", action: #selector(InputCaptureView.pasteAsKeystrokes(_:)), keyEquivalent: "v")
        typed.keyEquivalentModifierMask = [.command, .option, .shift]
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Find…", action: #selector(PickerWindow.performFindPanelAction(_:)), keyEquivalent: "f")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        main.addItem(editItem)

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(.separator())
        window.addItem(withTitle: "Hide Title Bar Automatically", action: #selector(PortalWindow.toggleTitleBarAutoHide(_:)), keyEquivalent: "")
        window.addItem(.separator())
        routeItem = window.addItem(withTitle: Self.routeTitle(nil), action: nil, keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        let windowItem = NSMenuItem()
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.windowsMenu = window
        NSApp.mainMenu = main
    }

    static func routeTitle(_ route: RouteInfo?) -> String {
        route?.menuTitle ?? "Connection: Not connected"
    }

    func routeChanged(_ route: RouteInfo?) {
        routeItem?.title = Self.routeTitle(route)
        routeItem?.toolTip = connection?.activeAddress.map { "Signaling through \($0)" }
        picker?.route = route?.kind.label
        for p in portals.values { p.showRoute(route) }
    }

    @objc func showPicker() {
        guard let picker else { showConnect(address: nil); return }
        updatePresence(adding: picker)
        picker.makeKeyAndOrderFront(nil)
        NSApp.activate()
        connection?.refresh()
    }
    @objc func toggleMute(_ item: NSMenuItem) {
        var s = ViewerPrefs.current
        s.playSound = muted
        ViewerPrefs.save(s)
        applySettings(s)
    }

    func applySettings(_ s: ViewerSettings) {
        muted = !s.playSound
        muteItem?.state = muted ? .on : .off
        connection?.muted = muted
        settingsWindow?.reflect(s)
        for p in portals.values { p.applyTitleBar(global: Self.hideTitleBar(s)) }
    }

    @objc func showSettings() { showSettings(tab: nil) }

    func showSettings(tab: SettingsWindow.Tab?, link: (() -> String)? = nil, password: (() -> String)? = nil) {
        let w = settingsWindow ?? SettingsWindow(sharing: SharingTab(
            host: { [weak self] in self?.hosting }, hostingOn: { [weak self] in self?.hosting != nil },
            overridden: HostingSwitch.overridden(environment), change: { [weak self] on in self?.setHosting(on) },
            link: link, password: password))
        w.onChange = { [weak self] s in self?.applySettings(s) }
        settingsWindow = w
        w.present(tab: tab)
    }

    @objc func restartHost() {
        guard let c = connection else { return }
        let alert = NSAlert()
        alert.messageText = "Restart Porthole on \(c.hostAddress)?"
        alert.informativeText = "Every window open from that Mac closes, for all viewers. Its watchdog starts it again in a few seconds."
        alert.addButton(withTitle: "Restart")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        c.send(Message(.restart))
    }

    @objc func connectToHost() { showConnect(address: connection?.hostAddress) }

    func showConnect(address: String?, ask: String? = nil) {
        let w = connectWindow ?? makeConnectWindow()
        w.cancelQuits = connection == nil && hosting == nil
        updatePresence(adding: w)
        if let address { w.fill(address) }
        if let ask { w.ask(ask) }
        w.showRecents(RecentPortals.forConnect(RecentPortals.load(in: portholeSupportDirectory())))
        discovery.start()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func makeConnectWindow() -> ConnectWindow {
        let w = ConnectWindow()
        connectWindow = w
        discovery.onChange = { [weak self, weak w] in
            guard let self, let w else { return }
            w.show(self.discovery.hosts, scanning: self.discovery.scanning, problem: self.discovery.problem, preferTailscale: self.discovery.tailscaleRunning,
                   hasAccess: PasswordStore.hasAccess)
        }
        w.onRefresh = { [weak self] in self?.discovery.refresh() }
        w.onCancel = { [weak self, weak w] in
            guard let self else { return }
            if self.connection == nil && self.hosting == nil { self.quitApp() }
            w?.close()
        }
        w.onClose = { [weak self] in self?.discovery.stop() }
        w.onForget = { [weak self] host, address in self?.forget(host, address: address) }
        w.onSubmit = { [weak self] address, name, secret in self?.submit(address: address, name: name, secret: secret) }
        w.onRequestPairing = { [weak self] address, name in self?.requestPairing(address: address, name: name) }
        w.onRecent = { [weak self] p in self?.reopenRecent(p) }
        return w
    }

    func askText(_ name: String?, _ address: String) -> String {
        "Type the pairing code from \(name ?? address): on that Mac, click the Porthole menu-bar icon and choose Pair a New Viewer…."
            + (pairAgain.contains(address) ? "" : " Its password works too.")
    }

    func unreadablePairing(_ address: String) -> String? {
        PasswordStore.trust.unreadablePairing(at: address).map {
            "Porthole \($0) Or pair again: on that Mac, click the Porthole menu-bar icon, choose Pair a New Viewer… and type the code here."
        }
    }

    func askForAccess(address: String, name: String?) {
        if !pairAgain.contains(address), let unreadable = unreadablePairing(address) {
            connectWindow?.ask(unreadable)
        } else {
            requestPairing(address: address, name: name)
        }
    }

    func reopenRecent(_ p: RecentPortal) {
        VLog.info("recent: reopening \(p.app) — \(p.title) on \(p.hostName) (\(p.host))")
        if let c = connection, RecentPortals.sameHost(c.hostAddress, p.host) {
            pendingRecent = p
            connectWindow?.close()
            picker?.makeKeyAndOrderFront(nil)
            c.refresh()
            return
        }
        guard let (cred, id) = PasswordStore.credential(for: p.host) else {
            connectWindow?.fill(p.host)
            askForAccess(address: p.host, name: p.hostName)
            return
        }
        pendingRecent = p
        startConnection(address: p.host, name: p.hostName, credential: cred, saved: true, hostID: id)
    }

    func requestPairing(address: String, name: String?) {
        guard let w = connectWindow else { return }
        w.setBusy(true, "Asking…")
        Task {
            let reply = await HostDiscovery.requestPairing(address: address, device: PasswordStore.device.id, name: PasswordStore.deviceName)
            w.setBusy(false)
            switch reply {
            case .shown(let host):
                w.ask("\(host) is showing a pairing code for this Mac. Type it here; after that this Mac can view it without a password.")
            case .older:
                w.ask(askText(name, address))
            case .refused(let why):
                w.ask(askText(name, address))
                w.showError(why)
            }
        }
    }

    func submit(address: String, name: String?, secret: String?) {
        guard let w = connectWindow else { return }
        guard splitHostAddress(address) != nil else {
            w.showError("\"\(address)\" isn't a host address. Use a name or IP, optionally with :port.")
            return
        }
        guard let secret, !secret.isEmpty else {
            if !pairAgain.contains(address), let (cred, id) = PasswordStore.credential(for: address) {
                startConnection(address: address, name: name, credential: cred, saved: true, hostID: id)
            } else {
                askForAccess(address: address, name: name)
            }
            return
        }
        guard looksLikePairingCode(secret) else {
            startConnection(address: address, name: name, credential: .password(secret), saved: false)
            return
        }
        w.setBusy(true)
        Task {
            let device = PasswordStore.device
            let reply = await HostDiscovery.pair(address: address, code: secret, device: device.id, name: PasswordStore.deviceName)
            w.setBusy(false)
            switch reply {
            case .paired(let deviceSecret, let id, let hostName):
                savePairing(deviceSecret, hostID: id, hostName: hostName, address: address, name: name, replacing: false)
            case .refused(let why):
                Sounds.play(.pairingFailed)
                w.showError(why)
            }
        }
    }

    func savePairing(_ secret: String, hostID: String?, hostName: String?, address: String, name: String?, replacing: Bool) {
        guard let w = connectWindow else { return }
        let key = hostKeyForTrust(hostID: hostID, address: address)
        switch PasswordStore.savePairing(hostID: key, name: hostName ?? name ?? address, address: address, secret: secret, replacing: replacing) {
        case .saved:
            pairAgain.remove(address)
            Sounds.play(.paired)
            startConnection(address: address, name: name ?? hostName, credential: .device(id: PasswordStore.device.id, secret: secret),
                            saved: true, hostID: key)
        case .failed:
            w.showError("Paired, but the Keychain refused to keep the pairing. Try again.")
        case .exists(let old):
            let replacement = PairingReplacement(old: old, name: hostName, address: address)
            if !w.isVisible { showConnect(address: address) }
            let alert = NSAlert()
            alert.messageText = replacement.question
            alert.informativeText = replacement.detail
            alert.addButton(withTitle: "Keep Old Pairing")
            alert.addButton(withTitle: "Replace")
            alert.beginSheetModal(for: w.attachedSheet ?? w) { [weak self, weak w] answer in
                guard answer == .alertSecondButtonReturn else {
                    w?.showError("\(replacement.kept) In that case pair once more with a new code and choose Replace.")
                    return
                }
                self?.savePairing(secret, hostID: hostID, hostName: hostName, address: address, name: name, replacing: true)
            }
        }
    }

    func startConnection(address: String, name: String?, credential: ViewerCredential, saved: Bool, hostID: String? = nil) {
        connectWindow?.close()
        connect(host: address, credential: credential, name: name, saved: saved, hostID: hostID)
    }

    func forget(_ host: DiscoveredHost, address: String) {
        guard let w = connectWindow else { return }
        let alert = NSAlert()
        alert.messageText = "Forget \(host.name)?"
        alert.informativeText = "This Mac's pairing or saved password for \(host.name) is deleted. To connect again you need a new pairing code or the browser password from that Mac."
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: w) { [weak self, weak w] answer in
            guard let self, answer == .alertFirstButtonReturn else { return }
            let addresses = PasswordStore.forget(address)
            let gone = { (a: String) in addresses.contains { RecentPortals.sameHost($0, a) } }
            if let c = self.connection, gone(c.hostAddress) {
                self.leaveHost()
                self.connection = nil
                self.routeChanged(nil)
                w?.cancelQuits = self.hosting == nil
            }
            if UserDefaults.standard.string(forKey: "host").map(gone) == true { UserDefaults.standard.removeObject(forKey: "host") }
            self.discovery.onChange?()
        }
    }

    func leaveHost() {
        for p in portals.values { p.close() }
        closeCompanions { _ in true }
        dismissedCompanions.removeAll()
        if let old = connection { Task { await old.disconnect() } }
        picker?.close()
    }

    func connect(host: String, credential: ViewerCredential, name: String? = nil, saved: Bool = false, hostID: String? = nil) {
        leaveHost()
        hostName = name ?? host
        let c = Connection(hostAddress: host, credential: credential, hostID: hostID, name: name)
        connection = c
        clip.applied(changeCount: NSPasteboard.general.changeCount)
        routeChanged(nil)
        c.muted = muted
        let picker = PickerWindow(hostName: name ?? host) { [weak self] info in self?.open(info) } refresh: { [weak c] in c?.refresh() }
        picker.hostAddress = host
        picker.recents = { RecentPortals.load(in: portholeSupportDirectory()) }
        self.picker = picker
        updatePresence(adding: picker)
        picker.makeKeyAndOrderFront(nil)
        NSApp.activate()
        c.onWindows = { [weak self, weak picker] list in
            picker?.show(list)
            self?.autoOpen(list)
        }
        c.onError = { [weak self, weak picker] msg in
            picker?.showError(msg)
            if msg == LockNotice.control { self?.portals.values.forEach { $0.hostLocked() } }
        }
        c.onUnlock = { [weak self, weak c] m in
            guard let self, let c, self.connection === c else { return }
            self.unlockAnswered(m)
        }
        picker.onUnlock = { [weak self, weak picker] in self?.askUnlock(from: picker) }
        c.onClosed = { [weak self] id in
            guard let self else { return }
            self.dismissedCompanions[id] = nil
            self.closeCompanions { $0 == id }
            self.portals[id]?.close()
        }
        c.onCompanion = { [weak self] m in self?.companionOffered(m) }
        c.isCompanion = { [weak self] id in self?.companions[id] != nil }
        c.onSized = { [weak self] m in if let id = m.win { self?.portals[id]?.hostSized(m) } }
        c.onOpenError = { [weak self] id, msg in (self?.portals[id] ?? self?.companions[id])?.show(.failed(msg)) }
        c.onRoute = { [weak self, weak c] route in
            guard let self, let c, self.connection === c else { return }
            self.routeChanged(route)
        }
        c.onLink = { [weak self] state in
            self?.portals.values.forEach { $0.linkChanged(state) }
        }
        c.onClipboard = { [weak self] text in self?.clipboardFromHost(text) }
        c.onIcon = { [weak self, weak picker] id, png in
            self?.icons[id] = png
            picker?.setIcon(id, png: png)
        }
        c.onThumb = { [weak picker] id, jpeg in picker?.setThumb(id, jpeg: jpeg) }
        c.streamSettings = { ViewerSettings(lookup: { UserDefaults.standard.object(forKey: $0) }) }
        picker.onThumbsWanted = { [weak c] in c?.requestThumbnails() }
        picker.onIconWanted = { [weak c] id in c?.requestIcon(id) }
        var remembered = false
        let connected = { [weak self] in
            self?.pairAgain.remove(host)
            guard !remembered else { return }
            remembered = true
            UserDefaults.standard.set(host, forKey: "host")
            if case .password(let password) = credential, PasswordStore.trust.host(forAddress: host) == nil, !PasswordStore.save(password, for: host) {
                VLog.warn("the Keychain refused the password for \(host); it will be asked for again next time")
            }
            PasswordStore.knownHosts = rememberHost(PasswordStore.knownHosts, KnownHost(name: name ?? host, address: host))
        }
        c.onNeedsPairing = { [weak self] in self?.pairAgain.insert(host) }
        c.onReconnected = { [weak self, weak c, weak picker] in
            guard let self, let c, self.connection === c else { return }
            connected()
            self.clip.applied(changeCount: NSPasteboard.general.changeCount)
            picker?.showError("Reconnected.")
            c.requestList()
            self.closeCompanions { _ in true }
            self.dismissedCompanions.removeAll()
            for (id, portal) in self.portals {
                portal.reopen()
                self.request(id, into: portal, fit: false)
            }
        }
        Task {
            do {
                try await c.connect()
                connected()
                c.requestList()
            } catch {
                guard self.connection === c, !(error is CancellationError) else { return }
                picker.showError(error.localizedDescription)
                guard let failure = error as? ConnectFailure else { return }
                if failure.needsPairing {
                    pairAgain.insert(host)
                    showConnect(address: host)
                    connectWindow?.showError(failure.localizedDescription)
                } else if saved, case .refused = failure {
                    showConnect(address: host, ask: "The saved password for \(name ?? host) was refused. " + askText(name, host))
                }
            }
        }
    }

    var autoOpenMatch = ProcessInfo.processInfo.environment["PORTHOLE_OPEN"]

    func listenForOpenRequests() {
        openObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(OpenRequest.notification), object: String(ProcessInfo.processInfo.processIdentifier), queue: .main) { [weak self] note in
            guard let request = OpenRequest(userInfo: note.userInfo) else { return }
            MainActor.assumeIsolated { self?.handle(request) }
        }
    }

    func handle(_ request: OpenRequest) {
        let saved = PasswordStore.credential(for: request.address)
        let reply: OpenReply
        switch request.plan(connectedTo: connection?.hostAddress, hasCredential: saved != nil) {
        case .refreshList:
            VLog.info("cli open handed over: window \(request.windowID) on \(request.address)")
            autoOpenMatch = request.match
            connection?.refresh()
            reply = OpenReply(token: request.token, ok: true, message: "the running Porthole is opening it")
        case .connect:
            guard let (cred, id) = saved else { return }
            VLog.info("cli open handed over: connecting to \(request.address) for window \(request.windowID)")
            autoOpenMatch = request.match
            connect(host: request.address, credential: cred, saved: true, hostID: id)
            reply = OpenReply(token: request.token, ok: true, message: "the running Porthole switched to \(request.address) to open it")
        case .noCredential:
            reply = OpenReply(token: request.token, ok: false, message: "the running Porthole "
                + (PasswordStore.trust.unreadablePairing(at: request.address) ?? "has no saved pairing or password for \(request.address)"))
        }
        if reply.ok { NSApp.activate() }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(OpenRequest.replyNotification), object: request.token, userInfo: reply.userInfo, deliverImmediately: true)
    }

    func autoOpen(_ list: [WindowInfo]) {
        if let p = pendingRecent, let c = connection, RecentPortals.sameHost(c.hostAddress, p.host) {
            pendingRecent = nil
            if let w = RecentPortals.match(p, in: list) { open(w) } else {
                picker?.showError("\(RecentPortals.chipTitle(p)) isn't open on \(p.hostName) any more.")
            }
            return
        }
        guard let info = autoOpenWindow(autoOpenMatch, in: list) else { return }
        autoOpenMatch = nil
        open(info)
    }

    func open(_ info: WindowInfo) {
        if let existing = portals[info.id] { existing.makeKeyAndOrderFront(nil); return }
        guard let c = connection else { return }
        ViewerRecents.opened(info, host: c.hostAddress, name: hostName)
        icons[info.id] = nil
        c.requestIcon(info.id)
        let portal = PortalWindow(windowID: info.id, title: info.portalTitle, subtitle: hostName, app: info.app,
                                  size: CGSize(width: info.w, height: info.h), connection: c)
        portal.onClose = { [weak self] in
            Sounds.play(.portalClosed)
            self?.connection?.close(info.id)
            self?.portals[info.id] = nil
            self?.tiles.remove(info.id)
            self?.closeCompanions { [weak self] in self?.companions[$0]?.companionOf == info.id }
            self?.dismissedCompanions = self?.dismissedCompanions.filter { $0.value != info.id } ?? [:]
        }
        portal.onLayout = { [weak self, weak portal] in
            guard let self, let portal else { return }
            for child in self.companions.values where child.companionOf == info.id {
                if let m = child.companionOffer { child.place(companion: m, over: portal) }
            }
        }
        portal.onRetry = { [weak self, weak portal] in
            guard let self, let portal else { return }
            if self.connection?.gaveUp == true { self.connection?.retry(); return }
            self.request(info.id, into: portal)
        }
        portal.onUnlock = { [weak self, weak portal] in self?.askUnlock(from: portal) }
        portal.wholeScreen = info.screen == true
        portal.showRoute(c.route)
        portal.unlocking = unlockStartedAt != nil
        portals[info.id] = portal
        portal.applyTitleBar(global: Self.hideTitleBar(ViewerPrefs.current))
        updatePresence(adding: portal)
        portal.makeKeyAndOrderFront(nil)
        NSApp.activate()
        startTile(info, portal: portal)
        request(info.id, into: portal)
    }

    func companionOffered(_ m: Message) {
        guard let id = m.win, let parentID = m.of, let parent = portals[parentID], let c = connection,
              dismissedCompanions[id] == nil else { return }
        if let existing = companions[id] {
            existing.place(companion: m, over: parent)
            return
        }
        let portal = PortalWindow(windowID: id, title: parent.title, subtitle: hostName, app: "", size: CGSize(width: m.w ?? 400, height: m.h ?? 300),
                                  connection: c, companion: true)
        portal.companionOf = parentID
        portal.onClose = { [weak self, weak portal] in
            guard let self else { return }
            if portal?.closedByHost != true { self.dismissedCompanions[id] = parentID }
            self.connection?.close(id)
            self.companions[id] = nil
        }
        portal.onRetry = { [weak self, weak portal] in
            guard let self, let portal else { return }
            if self.connection?.gaveUp == true { self.connection?.retry(); return }
            self.request(id, into: portal, fit: false)
        }
        companions[id] = portal
        portal.place(companion: m, over: parent)
        parent.addChildWindow(portal, ordered: .above)
        if parent.isKeyWindow || NSApp.isActive { portal.makeKeyAndOrderFront(nil) } else { portal.orderFront(nil) }
        request(id, into: portal, fit: false)
    }

    func closeCompanions(where match: (UInt32) -> Bool) {
        for id in companions.keys.sorted() where match(id) {
            guard let p = companions[id] else { continue }
            p.closedByHost = true
            p.parent?.removeChildWindow(p)
            p.close()
        }
    }

    static func hideTitleBar(_ s: ViewerSettings) -> Bool {
        TitleBarReveal.global(saved: s.hideTitleBar, environment: ProcessInfo.processInfo.environment)
    }

    func request(_ id: UInt32, into portal: PortalWindow, fit: Bool = true) {
        guard let c = connection else { return }
        c.open(id) { [weak portal] track, reply in
            guard let portal else { return }
            if fit, let w = reply.w, let h = reply.h { portal.fit(remote: CGSize(width: w, height: h)) }
            portal.attach(track)
            if fit { Sounds.play(.portalOpened) }
        }
        let host = hostName
        let attempt = portal.beginRequest()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak portal] in
            guard let portal, portal.isOpening, portal.requests == attempt else { return }
            portal.show(.failed("No picture arrived from \(host). It may be busy, asleep or locked."))
        }
    }

    func startTile(_ info: WindowInfo, portal: PortalWindow) {
        Task {
            for _ in 0..<30 where icons[info.id] == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard portals[info.id] === portal else { return }
            tiles.show(win: info.id, app: info.app, icon: icons.removeValue(forKey: info.id) ?? localIcon(info))
        }
    }

    func localIcon(_ info: WindowInfo) -> Data? {
        let image = info.screen == true ? NSWorkspace.shared.icon(forFile: "/System/Applications/Utilities/Screen Sharing.app") : info.bundle.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .applicationBundle)
        var rect = CGRect(x: 0, y: 0, width: AppIcon.pixels, height: AppIcon.pixels)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil).flatMap { AppIcon.png(from: $0) }
    }

    func raise(_ id: UInt32) {
        guard let portal = portals[id] else { return }
        if portal.isMiniaturized { portal.deminiaturize(nil) }
        portal.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let h = hosting, h.started, !h.isGallery {
            let marker = ExitMarker.onTerminate(sessionEnding: sessionEnding || Self.systemQuitEvent)
            HostFiles.writeMarker(marker, unlessPresent: true)
            Log.info("asked to quit (\(HostFiles.readMarker()?.rawValue ?? marker.rawValue))", .host)
        }
        return .terminateNow
    }

    static var systemQuitEvent: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == AEEventID(kAEQuitApplication),
              let reason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.typeCodeValue else { return false }
        return [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart, kAEShutDown].map { OSType($0) }.contains(reason)
    }

    func applicationWillTerminate(_ note: Notification) {
        tiles.removeAll()
        hosting?.willTerminate()
    }

    func pollClipboard() {
        guard !portals.isEmpty, let c = connection else { return }
        let pb = NSPasteboard.general
        guard let text = clip.outgoing(changeCount: pb.changeCount, types: { pb.types?.map(\.rawValue) ?? [] },
                                       text: { pb.string(forType: .string) }) else { return }
        c.sendClipboard(text)
    }

    func clipboardFromHost(_ text: String) {
        guard clip.incoming(text) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        clip.applied(changeCount: pb.changeCount)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
