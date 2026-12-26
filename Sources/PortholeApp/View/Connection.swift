import AppKit
import Foundation
import LiveKit
import PortholeCore

@MainActor
final class Connection: NSObject, RoomDelegate {
    let hostAddress: String
    let credential: ViewerCredential
    let hostID: String?
    let label: String
    private(set) var activeAddress: String?
    private(set) var route: RouteInfo?
    var onRoute: ((RouteInfo?) -> Void)?
    private var sdkReconnecting = false
    private var routeTask: Task<Void, Never>?
    private var tailscaleTask: Task<Void, Never>?
    private var overTailscale = false
    let room = Room()
    var onWindows: (([WindowInfo]) -> Void)?
    var onError: ((String) -> Void)?
    var onClosed: ((UInt32) -> Void)?
    var onClipboard: ((String) -> Void)?
    var onIcon: ((UInt32, Data) -> Void)?
    var onThumb: ((UInt32, Data) -> Void)?
    var onOpenError: ((UInt32, String) -> Void)?
    var isCompanion: (UInt32) -> Bool = { _ in false }
    var onSized: ((Message) -> Void)?
    var onCompanion: ((Message) -> Void)?
    var onLink: ((LinkState) -> Void)?
    var onUnlock: ((Message) -> Void)?
    private(set) var hostLocked = false
    var streamSettings: () -> ViewerSettings = { ViewerSettings() }

    enum LinkState { case connected, reconnecting, disconnected(String) }
    private var pending: [UInt32: (VideoTrack, Message) -> Void] = [:]
    private var openedReplies: [UInt32: Message] = [:]
    private var listening = SharedUse<String, UInt32>()
    var muted = false { didSet { applyVolume() } }
    var onReconnected: (() -> Void)?
    private var closing = false
    private var reconnecting = false
    private var unproven = false
    private var establishing = false
    private var handlersReady = false
    private var attempt = 0
    private var connectedAt: Date?
    private var wasConnected = false
    private var refused = false
    private var hostWatch = HostWatch()
    private var pause: Task<Void, Never>?
    private var clipboardSend: Task<Void, Never>?
    var onNeedsPairing: (() -> Void)?

    init(hostAddress: String, credential: ViewerCredential, hostID: String? = nil, name: String? = nil) {
        self.hostAddress = hostAddress
        self.credential = credential
        self.hostID = hostID
        label = connectLabel(name: name, address: hostAddress)
    }

    private var isPaired: Bool {
        if case .device = credential { return true }
        return false
    }

    var hostParticipant: RemoteParticipant? {
        room.remoteParticipants[Participant.Identity(from: "host")]
    }

    private var isLive: Bool {
        room.connectionState == .connected && !reconnecting && !sdkReconnecting && !unproven && !closing
    }

    func connect() async throws {
        do { try await establish() } catch {
            gaveUp = true
            refused = (error as? ConnectFailure)?.isFinal == true
            throw error
        }
    }

    private func establish() async throws {
        establishing = true
        defer { establishing = false }
        do {
            try await connectOnce()
            if unproven || room.connectionState != .connected {
                await room.disconnect()
                unproven = false
                throw ConnectFailure.unreachable(label)
            }
            connectedAt = Date()
            wasConnected = true
            hostWatch.joined(with: hostParticipant?.sid?.stringValue)
            VLog.info("connected to \(hostAddress)\(activeAddress.map { $0 == hostAddress ? "" : " via \($0)" } ?? "")")
        } catch {
            if !(error is CancellationError) { VLog.warn("connect to \(hostAddress) failed: \(error.localizedDescription)") }
            throw error
        }
    }

    private func connectOnce() async throws {
        let mode = RouteFinder.mode()
        let plan = await RouteFinder.plan(saved: hostAddress, hostID: hostID, credential: credential, mode: mode)
        guard !closing else { throw CancellationError() }
        guard !plan.isEmpty else { throw ConnectFailure.noRoute(RoutePlan.noRouteMessage(mode: mode, hostName: label)) }
        VLog.info("route: \(mode.rawValue) mode, trying \(plan.map(\.address).joined(separator: ", "))")
        switch credential {
        case .password: try await connect(via: plan[0])
        case .device:
            let credential = self.credential
            try await HostSearch.connect(plan: plan, label: label, onTailscale: { RouteFinder.onTailscale() }, resolve: { await RouteFinder.resolve($0, budget: $1) }, challenge: { target in
                await RouteFinder.challenge(target.address, credential: credential, expectedID: target.expectedID, budget: target.budget)
            }, connect: { [weak self] target in
                guard let self else { throw CancellationError() }
                return try await self.connect(via: target)
            }, leave: { [weak self] in
                await self?.leaveUnproven()
            }, log: { VLog.info($0) })
        }
    }

    @discardableResult
    private func connect(via target: RouteCandidate) async throws -> Bool {
        guard !closing else { throw CancellationError() }
        guard let tokenAt = tokenRequest(hostAddress: target.address, credential: credential,
                                         name: shortHostName(ProcessInfo.processInfo.hostName)) else { throw ConnectFailure.badAddress(target.address) }
        guard let (status, data) = await RouteFinder.fetch(tokenAt.url, budget: target.budget) else { throw ConnectFailure.unreachable(label) }
        let reply = parseTokenReply(status: status, body: data, openKey: tokenAt.openKey)
        guard case .ok(let given, let token) = reply else { throw ConnectFailure(tokenReply: reply, status: status, label: label, paired: isPaired) }
        guard let url = isPaired ? pinnedSignalingURL(given, to: target.address) : given else { throw ConnectFailure.unproven(label) }
        try await setUpOnce()
        guard !closing else { throw CancellationError() }
        unproven = false
        do {
            try await room.connect(url: url, token: token, connectOptions: ConnectOptions(autoSubscribe: false),
                                   roomOptions: RoomOptions(adaptiveStream: false, dynacast: false))
        } catch {
            VLog.warn("route: the video connection through \(target.address) failed: \(error.localizedDescription)")
            throw closing ? CancellationError() : ConnectFailure.noVideo(label)
        }
        if closing { await room.disconnect(); throw CancellationError() }
        sdkReconnecting = false
        activeAddress = target.address
        overTailscale = target.scope == .tailscale && RouteFinder.onTailscale()
        VLog.info("route: signaling via \(target.address) (\(signalingRoute(address: target.address)?.kind.label ?? "unknown"))")
        setRoute(signalingRoute(address: target.address), media: false)
        watchRoute()
        watchTailscale()
        return overTailscale
    }

    private func leaveUnproven() async {
        unproven = true
        await room.disconnect()
        unproven = false
        forgetRoute()
    }

    private var mediaRouteKnown = false

    private func setRoute(_ info: RouteInfo?, media: Bool) {
        if !media && mediaRouteKnown { return }
        if media { mediaRouteKnown = true }
        guard info != route else { return }
        route = info
        if media, let info { VLog.info("route: \(info.text), signaling via \(activeAddress ?? hostAddress)") }
        onRoute?(info)
    }

    private func watchRoute() {
        guard routeTask == nil else { return }
        routeTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.checkRoute() else { return }
                try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
            }
        }
    }

    private func checkRoute() async -> UInt64? {
        guard !closing else { return nil }
        await refreshMediaRoute()
        return mediaRouteKnown ? 15 : 2
    }

    private func refreshMediaRoute() async {
        guard !sdkReconnecting, !reconnecting else { return }
        let tracks = hostParticipant?.trackPublications.values.compactMap { ($0 as? RemoteTrackPublication)?.track as? RemoteVideoTrack } ?? []
        guard let track = tracks.first, let info = await RouteFinder.mediaRoute(of: track) else { return }
        setRoute(info, media: true)
    }

    private func forgetRoute() {
        mediaRouteKnown = false
        activeAddress = nil
        overTailscale = false
        setRoute(nil, media: false)
    }

    private func setUpOnce() async throws {
        guard !handlersReady else { return }
        room.add(delegate: self)
        try await room.registerTextStreamHandler(for: clipboardTopic) { [weak self] reader, identity in
            guard identity.stringValue == "host",
                  let text = try await ClipboardSync.collect(reader, declaredBytes: reader.info.totalLength) else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.unproven else { return }
                self.clipboardSend?.cancel()
                self.onClipboard?(text)
            }
        }
        try await room.registerByteStreamHandler(for: iconTopic) { [weak self] reader, identity in
            guard identity.stringValue == "host", let win = AppIcon.window(from: reader.info.attributes) else { return }
            let png = try await reader.readAll()
            guard AppIcon.isAcceptable(png) else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.unproven else { return }
                self.onIcon?(win, png)
            }
        }
        try await room.registerByteStreamHandler(for: thumbTopic) { [weak self] reader, identity in
            guard identity.stringValue == "host", let win = AppIcon.window(from: reader.info.attributes) else { return }
            let jpeg = try await reader.readAll()
            guard WindowThumbnail.isAcceptable(jpeg) else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.unproven else { return }
                self.onThumb?(win, jpeg)
            }
        }
        handlersReady = true
    }

    nonisolated private static func kind(of error: LiveKitError) -> DisconnectKind {
        switch error.type {
        case .cancelled: return .byViewer
        case .participantRemoved: return .removed
        case .duplicateIdentity: return .replaced
        case .roomDeleted: return .roomGone
        default: return .lost
        }
    }

    private(set) var gaveUp = false

    func retry() {
        guard !closing else { return }
        if let pause {
            attempt = 0
            pause.cancel()
        } else if gaveUp {
            attempt = 0
            Task { await reconnect() }
        }
    }

    func retryUnlessRefused() {
        if !refused { retry() }
    }

    func refresh() {
        if isLive { requestList() } else { retry() }
    }

    private func reconnect(dropFirst: Bool = false) async {
        guard !reconnecting else { return }
        reconnecting = true
        gaveUp = false
        refused = false
        clipboardSend?.cancel()
        defer { reconnecting = false }
        if dropFirst {
            await room.disconnect()
            unproven = false
            sdkReconnecting = false
        }
        forgetRoute()
        onLink?(.reconnecting)
        if wasConnected {
            VLog.info("lost the connection to \(hostAddress); reconnecting")
            onError?("Lost the connection to \(label). Reconnecting…")
        }
        attempt = nextReconnectAttempt(previous: attempt, upFor: connectedAt.map { Date().timeIntervalSince($0) })
        connectedAt = nil
        var why = "Disconnected from \(label)."
        while !closing, let delay = reconnectDelay(after: .lost, attempt: attempt) {
            let pause = Task<Void, Never> { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            self.pause = pause
            await pause.value
            self.pause = nil
            guard !closing else { return }
            do {
                try await establish()
                if closing { await room.disconnect(); return }
                reconnecting = false
                VLog.info("reconnected to \(hostAddress)")
                reopenWindows()
                return
            } catch let err as ConnectFailure where err.isFinal || err.needsPairing {
                gaveUp = true
                refused = err.isFinal
                if err.needsPairing { onNeedsPairing?() }
                onLink?(.disconnected(err.localizedDescription))
                onError?(err.localizedDescription)
                return
            } catch {
                if closing { return }
                why = error.localizedDescription
                onError?("\(why) Trying again…")
                attempt = nextReconnectAttempt(previous: attempt, upFor: nil)
            }
        }
        guard !closing else { return }
        let text = "\(why) Click Try Again, or Refresh in the window list."
        gaveUp = true
        VLog.warn("gave up reconnecting to \(hostAddress)")
        onLink?(.disconnected(text))
        onError?(text)
    }

    private func dropUnproven() async {
        unproven = true
        if !establishing { await reconnect(dropFirst: true) }
    }

    private func watchTailscale() {
        guard isPaired, tailscaleTask == nil else { return }
        tailscaleTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                await self?.leaveStoppedTailscale()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func leaveStoppedTailscale() async {
        guard overTailscale, !closing, !reconnecting, !RouteFinder.onTailscale() else { return }
        VLog.info("route: this Mac isn't on Tailscale any more; leaving \(hostAddress)")
        await dropUnproven()
    }

    private func reopenWindows() {
        let queued = pending
        pending = [:]
        openedReplies = [:]
        listening = SharedUse()
        onReconnected?()
        for (id, then) in queued where pending[id] == nil { open(id, then: then) }
    }

    @discardableResult
    private func reopenForNewHost() -> Bool {
        guard hostWatch.isReplaced(by: hostParticipant?.sid?.stringValue) else { return false }
        VLog.info("\(hostAddress) left the room and came back; asking for its windows again")
        reopenWindows()
        return true
    }

    private lazy var outbox: AsyncStream<(Data, Bool)>.Continuation = {
        let (stream, cont) = AsyncStream<(Data, Bool)>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let room = self.room
        Task { [weak self] in
            for await (data, reliable) in stream where self?.unproven == false {
                let opts = DataPublishOptions(destinationIdentities: [Participant.Identity(from: "host")],
                                              topic: portholeTopic, reliable: reliable)
                try? await room.localParticipant.publish(data: data, options: opts)
            }
        }
        return cont
    }()

    func send(_ m: Message, reliable: Bool = true) {
        outbox.yield((m.encoded(), reliable))
    }

    func unlock(password: String) {
        var m = Message(.unlock)
        m.s = password
        VLog.info("unlock: asking \(hostAddress) to type the password into its lock screen")
        send(m)
    }

    func sendClipboard(_ text: String) {
        clipboardSend?.cancel()
        let opts = StreamTextOptions(topic: clipboardTopic, destinationIdentities: [Participant.Identity(from: "host")])
        clipboardSend = Task {
            for _ in 0..<RetryPolicy.clipboard.times where isLive && !Task.isCancelled {
                do {
                    _ = try await room.localParticipant.sendText(text, options: opts)
                    return
                } catch {
                    VLog.info("clipboard: sending failed: \(error.localizedDescription)")
                    try? await Task.sleep(nanoseconds: UInt64(RetryPolicy.clipboard.every * 1_000_000_000))
                }
            }
        }
    }

    func disconnect() async {
        closing = true
        routeTask?.cancel()
        tailscaleTask?.cancel()
        pause?.cancel()
        clipboardSend?.cancel()
        outbox.finish()
        await room.disconnect()
    }

    private var listAnswered = false
    private var listRequest = 0
    private var hostReportedError = false

    func requestList() {
        listAnswered = false
        hostReportedError = false
        listRequest += 1
        let request = listRequest
        var waiting: Bool { request == listRequest && !listAnswered && isLive }
        Task {
            for _ in 0..<50 where hostParticipant == nil && waiting { try? await Task.sleep(nanoseconds: 100_000_000) }
            for _ in 0..<RetryPolicy.list.times where hostParticipant != nil && waiting {
                send(Message(.list))
                try? await Task.sleep(nanoseconds: UInt64(RetryPolicy.list.every * 1_000_000_000))
            }
            guard waiting else { return }
            if hostParticipant == nil { onError?(ListNotice.hostAbsent) } else if !hostReportedError { onError?(ListNotice.noAnswer) }
        }
    }

    func open(_ id: UInt32, then: @escaping (VideoTrack, Message) -> Void) {
        VLog.info("open window \(id) on \(hostAddress)")
        pending[id] = then
        openedReplies[id] = nil
        ask(id)
    }

    private func ask(_ id: UInt32) {
        var m = Message(.open); m.win = id
        if let screen = NSScreen.main?.frame.size { m.sw = screen.width; m.sh = screen.height; m.ss = NSScreen.main.map { Double($0.backingScaleFactor) } }
        streamSettings().apply(to: &m)
        Task {
            for _ in 0..<RetryPolicy.open.times where pending[id] != nil && openedReplies[id] == nil {
                send(m)
                try? await Task.sleep(nanoseconds: UInt64(RetryPolicy.open.every * 1_000_000_000))
            }
        }
    }

    func requestThumbnails() {
        send(Message(.thumb))
    }

    func requestIcon(_ id: UInt32) {
        var m = Message(.icon); m.win = id
        send(m)
    }

    func close(_ id: UInt32) {
        VLog.info("close window \(id) on \(hostAddress)")
        pending[id] = nil
        openedReplies[id] = nil
        var m = Message(.close); m.win = id
        send(m)
        if let pub = publication(named: Message.trackName(for: id)) {
            Task { try? await pub.set(subscribed: false) }
        }
        if let audio = listening.owners[id], listening.remove(id), let pub = publication(named: audio) {
            Task { try? await pub.set(subscribed: false) }
        }
    }

    private func publication(named name: String) -> RemoteTrackPublication? {
        hostParticipant?.trackPublications.values.first(where: { $0.name == name }) as? RemoteTrackPublication
    }

    private func listen(_ id: UInt32, to audio: String) {
        guard listening.add(id, to: audio) else { return }
        subscribeAudioIfPublished(audio)
    }

    private func subscribeAudioIfPublished(_ name: String) {
        guard listening.keys.contains(name), let pub = publication(named: name) else { return }
        if pub.track is RemoteAudioTrack { applyVolume() } else { Task { try? await pub.set(subscribed: true) } }
    }

    private func applyVolume() {
        for name in listening.keys {
            (publication(named: name)?.track as? RemoteAudioTrack)?.volume = muted ? 0 : 1
        }
    }


    private func subscribeIfPublished(_ id: UInt32) {
        guard let pub = hostParticipant?.trackPublications.values
            .first(where: { $0.name == Message.trackName(for: id) }) as? RemoteTrackPublication else { return }
        if let track = pub.track as? VideoTrack { deliver(id, track) } else {
            Task { try? await pub.set(subscribed: true) }
        }
    }

    private func deliver(_ id: UInt32, _ track: VideoTrack) {
        guard let reply = openedReplies[id], let cb = pending.removeValue(forKey: id) else { return }
        openedReplies[id] = nil
        if let audio = reply.audio { listen(id, to: audio) }
        cb(track, reply)
    }


    nonisolated func room(_ room: Room, participant: RemoteParticipant?, didReceiveData data: Data,
                          forTopic topic: String, encryptionType: EncryptionType) {
        guard topic == portholeTopic, participant?.identity?.stringValue == "host", let m = Message.decode(data) else { return }
        Task { @MainActor in
            guard !self.unproven else { return }
            switch m.t {
            case .windows:
                self.listAnswered = true
                if !(m.list ?? []).isEmpty { self.hostLocked = false }
                self.onWindows?(m.list ?? [])
            case .opened:
                guard let id = m.win, self.pending[id] != nil else { return }
                self.openedReplies[id] = m
                self.subscribeIfPublished(id)
            case .closed: if let id = m.win { self.onClosed?(id) }
            case .sized: self.onSized?(m)
            case .companion: self.onCompanion?(m)
            case .unlock:
                VLog.info("unlock: \(m.on == true ? "unlocked" : "not unlocked"): \(m.msg ?? "")")
                if m.on == true { self.hostLocked = false }
                self.onUnlock?(m)
            case .error:
                self.hostReportedError = true
                if UnlockPrompt.isLockNotice(m.msg) { self.hostLocked = true }
                if let id = m.win, self.isCompanion(id) {
                    self.pending[id] = nil
                    self.onOpenError?(id, m.msg ?? "Unknown error")
                    return
                }
                if let id = m.win, self.pending.removeValue(forKey: id) != nil {
                    VLog.warn("host refused window \(id): \(m.msg ?? "unknown error")")
                    self.onOpenError?(id, m.msg ?? "Unknown error")
                }
                self.onError?(m.msg ?? "Unknown error")
            default: break
            }
        }
    }

    nonisolated func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        guard participant.identity?.stringValue == "host" else { return }
        Task { @MainActor in
            guard self.isLive, !self.reopenForNewHost() else { return }
            if !self.listAnswered { self.requestList() }
            for id in self.pending.keys where self.openedReplies[id] == nil { self.ask(id) }
        }
    }

    nonisolated func room(_ room: Room, participant: RemoteParticipant, didPublishTrack publication: RemoteTrackPublication) {
        if Message.isAudioTrackName(publication.name) {
            let name = publication.name
            Task { @MainActor in self.subscribeAudioIfPublished(name) }
            return
        }
        guard let id = Message.windowID(fromTrackName: publication.name) else { return }
        Task { @MainActor in if self.pending[id] != nil { self.subscribeIfPublished(id) } }
    }

    nonisolated func room(_ room: Room, participant: RemoteParticipant, didUnpublishTrack publication: RemoteTrackPublication) {
        guard participant.identity?.stringValue == "host" else { return }
        Task { @MainActor in if self.isLive { self.reopenForNewHost() } }
    }

    nonisolated func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        if Message.isAudioTrackName(publication.name) {
            Task { @MainActor in self.applyVolume() }
            return
        }
        guard let id = Message.windowID(fromTrackName: publication.name), let track = publication.track as? VideoTrack else { return }
        Task { @MainActor in self.deliver(id, track) }
    }

    nonisolated func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
        guard let error else { return }
        let kind = Self.kind(of: error)
        let text = "Disconnected from host: \(error.localizedDescription)"
        Task { @MainActor in
            guard !self.closing, !self.reconnecting, !self.establishing, room.connectionState == .disconnected else { return }
            VLog.info("disconnected from \(self.hostAddress): \(kind)")
            if reconnectDelay(after: kind, attempt: 1) != nil { await self.reconnect(); return }
            self.gaveUp = true
            self.refused = true
            self.onLink?(.disconnected(text))
            self.onError?(text)
        }
    }

    nonisolated func room(_ room: Room, didStartReconnectWithMode reconnectMode: ReconnectMode) {
        Task { @MainActor in
            guard !self.closing else { return }
            if self.isPaired, !(self.overTailscale && RouteFinder.onTailscale()) {
                await self.dropUnproven()
                return
            }
            self.sdkReconnecting = true
            self.onLink?(.reconnecting)
        }
    }

    nonisolated func room(_ room: Room, didCompleteReconnectWithMode reconnectMode: ReconnectMode) {
        Task { @MainActor in
            self.sdkReconnecting = false
            guard !self.closing, !self.unproven else { return }
            if reconnectMode == .full {
                self.hostWatch.joined(with: self.hostParticipant?.sid?.stringValue)
                self.reopenWindows()
            } else {
                self.onLink?(.connected)
                self.reopenForNewHost()
            }
        }
    }
}
