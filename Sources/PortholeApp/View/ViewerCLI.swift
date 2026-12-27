import Foundation
import PortholeCore

enum ViewerCLI {
    static func run(_ args: [String]) -> Int32? {
        switch viewerCommand(args) {
        case .app: return nil
        case .usage(let error):
            guard let error else { print(viewerUsage); return 0 }
            fail("\(error)\n\(viewerUsage)")
            return 2
        case .request(let host): return request(host)
        case .pair(let host, let code): return pair(host, code)
        case .machines(let json): MainActor.assumeIsolated { ViewerTools.machines(json: json) }
        case .list(let host, let json): MainActor.assumeIsolated { ViewerTools.list(host, json: json) }
        case .open(let host, let target): MainActor.assumeIsolated { ViewerTools.open(host, target: target) }
        case .recent(let n): MainActor.assumeIsolated { ViewerTools.recent(n) }
        }
    }

    private static func fail(_ s: String) {
        FileHandle.standardError.write(Data("porthole: \(s)\n".utf8))
    }

    private static func wait<T>(_ work: @escaping @Sendable () async -> T) -> T {
        let done = DispatchSemaphore(value: 0)
        let box = Box<T>()
        Task.detached {
            box.value = await work()
            done.signal()
        }
        done.wait()
        return box.value!
    }

    private final class Box<T>: @unchecked Sendable { var value: T? }

    private static func request(_ host: String) -> Int32 {
        let device = PasswordStore.device.id, name = PasswordStore.deviceName
        switch wait({ await HostDiscovery.requestPairing(address: host, device: device, name: name) }) {
        case .shown(let hostName):
            print("\(hostName) is showing a pairing code for this Mac (\(name)).")
            print("Type it with: porthole pair \(host) <code>")
            print("On a Mac with no screen, run porthole paircode there to see it.")
            return 0
        case .older:
            fail("\(host) runs an older Porthole without pairing requests. Choose Pair a New Viewer… on it, then porthole pair \(host) <code>.")
            return 1
        case .refused(let why):
            fail(why)
            return 1
        }
    }

    private static func confirms(_ replacement: PairingReplacement) -> Bool {
        FileHandle.standardError.write(Data("\(replacement.detail)\n".utf8))
        guard isatty(STDIN_FILENO) == 1 else { return false }
        FileHandle.standardError.write(Data("\(replacement.question) [y/N] ".utf8))
        return isYes(readLine())
    }

    private static func pair(_ host: String, _ code: String) -> Int32 {
        let device = PasswordStore.device.id, name = PasswordStore.deviceName
        switch wait({ await HostDiscovery.pair(address: host, code: code, device: device, name: name) }) {
        case .paired(let secret, let id, let hostName):
            let key = hostKeyForTrust(hostID: id, address: host)
            var saved = PasswordStore.savePairing(hostID: key, name: hostName ?? host, address: host, secret: secret, replacing: false)
            if case .exists(let old) = saved {
                let replacement = PairingReplacement(old: old, name: hostName, address: host)
                guard confirms(replacement) else {
                    fail("\(replacement.kept) In that case run porthole pair \(host) in Terminal with a new code and answer y.")
                    return 1
                }
                saved = PasswordStore.savePairing(hostID: key, name: hostName ?? host, address: host, secret: secret, replacing: true)
            }
            guard saved == .saved else {
                fail("The host accepted the code but the Keychain refused to keep the pairing.")
                return 1
            }
            print("Paired with \(hostName ?? host). This Mac (\(name)) can view it from now on.")
            return 0
        case .refused(let why):
            fail(why)
            return 1
        }
    }
}
