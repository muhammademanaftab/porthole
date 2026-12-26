import AppKit
import LiveKit
import PortholeCore

@MainActor
final class HostTrust: NSObject, RoomDelegate {
    let desk: PairingDesk
    let store = TrustStore(directory: HostConfig.directory)
    let identity = DeviceIdentity.loadOrCreate(in: HostConfig.directory)
    let localSecret = LocalSecret.create(in: HostConfig.directory)
    private let config: HostConfig
    private weak var host: HostRoom?
    private var pairingWindow: PairingWindow?
    private var pairedWindow: PairedMacsWindow?

    init(desk: PairingDesk, config: HostConfig) {
        self.desk = desk
        self.config = config
    }

    func attach(to host: HostRoom) {
        self.host = host
        host.room.add(delegate: self)
        host.accepts = { [weak self] who in self?.accepts(who) ?? false }
        host.recentlyUnpaired = { [store] in
            let changed = (try? FileManager.default.attributesOfItem(atPath: store.url.path))?[.modificationDate] as? Date
            var gate = GuestRoomGate.restored(fileChanged: changed)
            return gate.closed(live: [], now: Date())
        }
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.removeUnpaired() } }
        RunLoop.main.add(t, forMode: .common)
    }

    private var window: PairingWindow {
        let w = pairingWindow ?? PairingWindow(desk: desk)
        pairingWindow = w
        return w
    }

    func presentNewCode() { window.present() }

    nonisolated func requested(by who: PairRequester, code: String) {
        Log.info("pairing request from \(who.name) (\(who.id))", .trust)
        guard showsPairingWindow() else {
            print("Pairing request from \(who.name) (\(who.id)): code \(displayPairingCode(code))")
            fflush(stdout)
            return
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                Power.wakeDisplay()
                self.window.presentRequest()
            }
        }
    }

    nonisolated func unpaired(_ device: PairedDevice) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.revoke(device) } }
    }

    func showPaired() {
        let w = pairedWindow ?? PairedMacsWindow(trust: self)
        pairedWindow = w
        w.present()
    }

    func unpair(_ device: PairedDevice) {
        guard case .found(let gone) = store.unpair(device.id) else { pairedWindow?.reload(); return }
        revoke(gone)
    }

    func accepts(_ identity: String) -> Bool {
        acceptsIdentity(identity, isPaired: store.isPaired)
    }

    private func revoke(_ device: PairedDevice) {
        Log.info("unpaired \(device.name) (\(device.id))", .trust)
        pairedWindow?.reload()
        removeUnpaired()
    }

    private func removeUnpaired() {
        guard let host else { return }
        host.wholeMac.approvals.revokeUnpaired(isPaired: store.isPaired)
        let ids = revokedIdentities(host.room.remoteParticipants.keys.map(\.stringValue), isPaired: store.isPaired)
        guard !ids.isEmpty else { return }
        Task { await host.updateTrackPermissions() }
        for who in ids {
            Log.info("\(who) belongs to an unpaired Mac; disconnecting it", .trust)
            Task { await RoomAdmin.remove(who, config: config, why: "after unpairing") }
        }
    }

    nonisolated func roomDidConnect(_ room: Room) {
        Task { @MainActor in self.removeUnpaired() }
    }

    nonisolated func roomDidReconnect(_ room: Room) {
        Task { @MainActor in self.removeUnpaired() }
    }

    nonisolated func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        Task { @MainActor in self.removeUnpaired() }
    }
}
