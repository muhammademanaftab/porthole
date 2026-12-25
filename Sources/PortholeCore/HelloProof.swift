import CryptoKit
import Foundation

public func isIPLiteral(_ host: String) -> Bool {
    let h = bareHost(host)
    return parseDottedQuad(h) != nil || parseIPv6(h) != nil
}

func mappedIPv4(_ b: [UInt8]) -> UInt32? {
    guard b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff else { return nil }
    return b[12...].reduce(0) { $0 << 8 | UInt32($1) }
}

public enum HelloProof {
    public static let nonceBytes = 16

    public static func makeNonce(random: () -> UInt8 = { UInt8.random(in: 0...255) }) -> String {
        (0..<nonceBytes).map { _ in String(format: "%02x", random()) }.joined()
    }

    public static func isValidNonce(_ s: String) -> Bool {
        s.utf8.count == nonceBytes * 2 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public static func viewerKey(_ credential: ViewerCredential) -> Data? {
        guard case .device(_, let secret) = credential, !secret.isEmpty else { return nil }
        return Data(secretDigest(secret).utf8)
    }

    public static func deviceKey(secretHash: String) -> Data? {
        secretHash.isEmpty ? nil : Data(secretHash.utf8)
    }

    public static func message(nonce: String, hostID: String, address: String) -> Data {
        Data("porthole-hello-v1|\(nonce)|\(hostID)|\(bareHost(address))".utf8)
    }

    static let decoyKey = Data((0..<32).map { _ in UInt8.random(in: 0...255) })

    public static func proof(key: Data, nonce: String, hostID: String, address: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: message(nonce: nonce, hostID: hostID, address: address), using: SymmetricKey(data: key))
        return Data(mac).map { String(format: "%02x", $0) }.joined()
    }

    public static func verify(_ proof: String?, key: Data?, nonce: String, hostID: String?, address: String) -> Bool {
        guard let proof, let key, let hostID, DeviceIdentity.isValidID(hostID), isValidNonce(nonce), isIPLiteral(address) else { return false }
        return constantTimeEqual(proof.lowercased(), self.proof(key: key, nonce: nonce, hostID: hostID, address: address))
    }

    public static func url(hostAddress: String, credential: ViewerCredential, nonce: String) -> URL? {
        guard case .device(let id, _) = credential else { return nil }
        return hostURL(hostAddress, path: "/hello", ["device": id, "nonce": nonce])
    }

    public enum Answer: Equatable, Sendable {
        case confirmed(HostHello)
        case unconfirmed(HostHello?)
    }

    public static func check(status: Int?, body: Data?, credential: ViewerCredential, nonce: String, expectedID: String?, address: String) -> Answer {
        guard status == 200, let body, let hello = HostHello.parse(body) else { return .unconfirmed(nil) }
        if let expectedID, hello.id != expectedID { return .unconfirmed(hello) }
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let ok = verify(obj?["proof"] as? String, key: viewerKey(credential), nonce: nonce, hostID: hello.id, address: address)
        return ok ? .confirmed(hello) : .unconfirmed(hello)
    }

    public static func namesOtherHost(_ answer: Answer, expectedID: String?) -> Bool {
        guard case .unconfirmed(let hello) = answer, let expectedID, let id = hello?.id else { return false }
        return id != expectedID
    }

    public static func answer(query: [String: String], hostHeader: String, hostID: String?,
                              secretHash: (String) -> String?, ownsAddress: (String) -> Bool) -> String? {
        guard let nonce = query["nonce"], isValidNonce(nonce), let device = query["device"], !device.isEmpty,
              let hostID, DeviceIdentity.isValidID(hostID) else { return nil }
        let address = bareHost(WebRoutes.hostname(from: hostHeader))
        guard isIPLiteral(address), ownsAddress(address), DeviceIdentity.isValidID(device),
              let key = secretHash(device).flatMap(deviceKey) else {
            return proof(key: decoyKey, nonce: nonce, hostID: device, address: address)
        }
        return proof(key: key, nonce: nonce, hostID: hostID, address: address)
    }
}

public final class PasswordThrottle: @unchecked Sendable {
    public static let maxSources = 1024
    static let forgetAfter: TimeInterval = 86_400
    static let everyoneElse = "others"
    private let lock = NSLock()
    private var budgets: [String: (budget: GuessBudget, touched: Date)] = [:]
    private let clock: () -> Date
    private let file: URL?

    public init(clock: @escaping () -> Date = Date.init, file: URL? = nil) {
        self.clock = clock
        self.file = file
        let now = clock()
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let saved = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? dec.decode([String: GuessBudget].self, from: $0) } ?? [:]
        budgets = saved.mapValues { budget in
            var b = budget
            b.pausedUntil = b.pausedUntil.map { min($0, now.addingTimeInterval(GuessBudget.longestPause)) }
            return (b, b.pausedUntil ?? now)
        }
    }

    static func source(_ address: String) -> String {
        guard let bytes = parseIPv6(bareHost(address)) else { return address }
        return mappedIPv4(bytes).map(dottedQuad) ?? "\(hexString(Data(bytes[0..<8])))/64"
    }

    private func key(_ address: String, now: Date) -> String {
        let source = Self.source(address)
        if budgets[source] != nil || budgets.count < Self.maxSources { return source }
        budgets = budgets.filter { now < max($0.value.touched, $0.value.budget.pausedUntil ?? .distantPast).addingTimeInterval(Self.forgetAfter) }
        return budgets.count < Self.maxSources ? source : Self.everyoneElse
    }

    private func save() {
        guard let file else { return }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(budgets.mapValues(\.budget).filter { $0.value.pauses > 0 }) else { return }
        _ = writePrivately(data, to: file)
    }

    public func secondsPaused(_ address: String) -> Int? {
        lock.lock(); defer { lock.unlock() }
        let now = clock()
        return budgets[key(address, now: now)]?.budget.secondsPaused(now: now)
    }

    public func failed(_ address: String) {
        lock.lock(); defer { lock.unlock() }
        let now = clock()
        let source = key(address, now: now)
        var b = budgets[source]?.budget ?? GuessBudget()
        let pause = b.pausedUntil
        b.wrongGuess(now: now)
        budgets[source] = (b, now)
        if b.pausedUntil != pause { save() }
    }

    public func succeeded(_ address: String) {
        lock.lock(); defer { lock.unlock() }
        let gone = budgets.removeValue(forKey: key(address, now: clock()))
        if let gone, gone.budget.pauses > 0 { save() }
    }
}
