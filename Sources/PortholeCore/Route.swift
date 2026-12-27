import Foundation

public enum RouteMode: String, CaseIterable, Equatable, Sendable {
    case auto, local, tailscale

    public static let settingKey = "connection.route"
    public static let envKey = "PORTHOLE_ROUTE"

    public static func parse(_ s: String?) -> RouteMode? {
        switch s?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "auto", "automatic": return .auto
        case "local", "lan", "same-network", "samenetwork": return .local
        case "tailscale", "ts": return .tailscale
        default: return nil
        }
    }

    public static func setting(_ stored: Any?) -> RouteMode {
        parse(stored as? String) ?? .auto
    }

    public static func effective(setting: RouteMode, environment: [String: String] = ProcessInfo.processInfo.environment) -> RouteMode {
        parse(environment[envKey]) ?? setting
    }

    public var label: String {
        switch self {
        case .auto: return "Automatic"
        case .local: return "Same network only"
        case .tailscale: return "Tailscale only"
        }
    }
}

public enum AddressScope: Equatable, Sendable {
    case loopback, local, tailscale, other
}

public func bareHost(_ host: String) -> String {
    var h = host.trimmingCharacters(in: .whitespaces)
    if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
    if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }
    if h.hasSuffix(".") { h = String(h.dropLast()) }
    return h.lowercased()
}

func parseIPv6(_ s: String) -> [UInt8]? {
    var addr = in6_addr()
    guard s.contains(":"), inet_pton(AF_INET6, s, &addr) == 1 else { return nil }
    return withUnsafeBytes(of: &addr) { Array($0) }
}

public func canonicalLiteral(_ host: String) -> String? {
    let h = bareHost(host)
    if let ip = parseDottedQuad(h) { return dottedQuad(ip) }
    guard let b = parseIPv6(h) else { return nil }
    if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff { return b[12...].map(String.init).joined(separator: ".") }
    var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
    return inet_ntop(AF_INET6, b, &text, socklen_t(text.count)).map { String(cString: $0) }
}

func sameAddressKey(_ address: String) -> String? {
    guard let (host, port) = splitHostAddress(address) else { return nil }
    return "\(canonicalLiteral(host) ?? bareHost(host)) \(port)"
}

public func addressScope(_ host: String) -> AddressScope {
    let h = bareHost(host)
    if let ip = parseDottedQuad(h) { return ipv4Scope(ip) }
    if let b = parseIPv6(h) {
        if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return .loopback }
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {
            return ipv4Scope(UInt32(b[12]) << 24 | UInt32(b[13]) << 16 | UInt32(b[14]) << 8 | UInt32(b[15]))
        }
        if Array(b[0..<6]) == [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0] { return .tailscale }
        if b[0] == 0xfe && b[1] & 0xc0 == 0x80 { return .local }
        if b[0] & 0xfe == 0xfc { return .local }
        return .other
    }
    if h == "localhost" { return .loopback }
    if h.hasSuffix(".local") { return .local }
    if h.hasSuffix(".ts.net") { return .tailscale }
    return .other
}

func ipv4Scope(_ ip: UInt32) -> AddressScope {
    if ip >> 24 == 127 { return .loopback }
    if isTailscaleIPv4(ip) { return .tailscale }
    if ip >> 24 == 10 || ip >> 20 == (172 << 4 | 1) || ip >> 16 == (192 << 8 | 168) || ip >> 16 == (169 << 8 | 254) { return .local }
    return .other
}

func isPublicIPv4(_ address: String) -> Bool {
    guard let (host, _) = splitHostAddress(address), let ip = canonicalLiteral(host).flatMap(parseDottedQuad) else { return false }
    return ipv4Scope(ip) == .other
}

public struct RouteCandidate: Equatable, Sendable {
    public var address: String
    public var scope: AddressScope
    public var budget: TimeInterval
    public var expectedID: String?
    public var saved: Bool

    public init(address: String, scope: AddressScope, budget: TimeInterval = RoutePlan.lastBudget, expectedID: String? = nil, saved: Bool = false) {
        self.address = address; self.scope = scope; self.budget = budget; self.expectedID = expectedID; self.saved = saved
    }

    public var mustProve: Bool {
        !(saved && scope == .tailscale && splitHostAddress(address).map { isIPLiteral($0.host) } == true)
    }
}

public struct LocalSighting: Equatable, Sendable {
    public var address: String
    public var id: String?
    public var tailscaleIP: String?

    public init(address: String, id: String?, tailscaleIP: String? = nil) {
        self.address = address; self.id = id; self.tailscaleIP = tailscaleIP
    }
}

public enum RoutePlan {
    public static let localBudget: TimeInterval = 1.5
    public static let fallbackBudget: TimeInterval = 6
    public static let lastBudget: TimeInterval = 10

    public static func formatAddress(_ host: String, port: Int) -> String {
        let bracketed = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return port == Int(HostConfig.defaultHTTPPort) ? bracketed : "\(bracketed):\(port)"
    }

    public static func matching(_ hostID: String?, in hosts: [DiscoveredHost]) -> [DiscoveredHost] {
        guard let id = hostID.flatMap({ DeviceIdentity.isValidID($0) ? $0 : nil }) else { return [] }
        return hosts.filter { $0.viaBonjour && $0.hostID == id }
    }

    public static func namesToResolve(of hostID: String?, in hosts: [DiscoveredHost]) -> [String] {
        matching(hostID, in: hosts).compactMap(\.lanHost).filter { addressScope($0) == .local }.map(bareHost)
    }

    public static func sightings(of hostID: String?, in hosts: [DiscoveredHost], resolved: [String: String] = [:]) -> [LocalSighting] {
        var out: [LocalSighting] = []
        for h in matching(hostID, in: hosts) {
            for ip in [h.lanHost.flatMap { resolved[bareHost($0)] }, h.lanIP].compactMap({ $0 }) where isIPLiteral(ip) && addressScope(ip) == .local {
                let sighting = LocalSighting(address: formatAddress(bareHost(ip), port: h.port), id: h.hostID, tailscaleIP: h.tailscaleIP)
                if !out.contains(sighting) { out.append(sighting) }
            }
        }
        return out
    }

    public static func candidates(mode: RouteMode, saved: String, hostID: String?, local: [LocalSighting], known: [String],
                                  savedOnly: Bool = false) -> [RouteCandidate] {
        guard let savedKey = savedPasswordKey(saved), let (savedHost, savedPort) = splitHostAddress(saved) else { return [] }
        let id = hostID.flatMap { DeviceIdentity.isValidID($0) ? $0 : nil }
        let local = savedOnly || id == nil ? [] : local
        let known = savedOnly || id == nil ? [] : known
        let savedScope = addressScope(savedHost)
        var list: [RouteCandidate] = []
        var seen: Set<String> = []
        func add(_ address: String) {
            guard let key = savedPasswordKey(address), let (host, _) = splitHostAddress(address), !seen.contains(key) else { return }
            seen.insert(key)
            let saved = key == savedKey
            list.append(RouteCandidate(address: address, scope: addressScope(host), expectedID: id, saved: saved))
        }
        let sightedTS = local.compactMap(\.tailscaleIP).map { formatAddress($0, port: savedPort) }
        let tailscaleKnown = (known + sightedTS).filter { a in splitHostAddress(a).map { addressScope($0.host) == .tailscale && isIPLiteral($0.host) } ?? false }
        switch mode {
        case .auto:
            for s in local { add(s.address) }
            add(saved)
            for a in tailscaleKnown { add(a) }
        case .local:
            for s in local { add(s.address) }
            if savedScope == .local || savedScope == .loopback { add(saved) }
        case .tailscale:
            if savedScope == .tailscale || savedScope == .other { add(saved) }
            for a in tailscaleKnown { add(a) }
        }
        for i in list.indices {
            let last = i == list.count - 1
            if last {
                list[i].budget = lastBudget
            } else {
                list[i].budget = list[i].scope == .local || list[i].scope == .loopback ? localBudget : fallbackBudget
            }
        }
        return list
    }

    public static func literals(_ found: [String]) -> [String] {
        var out: [String] = []
        for ip in found.compactMap(canonicalLiteral) where !out.contains(ip) && !isLinkLocalIPv6(ip) { out.append(ip) }
        return out.filter { !$0.contains(":") } + out.filter { $0.contains(":") }
    }

    static func isLinkLocalIPv6(_ ip: String) -> Bool {
        parseIPv6(ip).map { $0[0] == 0xfe && $0[1] & 0xc0 == 0x80 } ?? false
    }

    public static func targets(for candidate: RouteCandidate, literals: [String]) -> [RouteCandidate] {
        guard let (host, port) = splitHostAddress(candidate.address) else { return [] }
        return literals.map { ip in
            RouteCandidate(address: formatAddress(ip, port: port), scope: addressScope(ip), budget: candidate.budget / Double(literals.count),
                           expectedID: candidate.expectedID, saved: candidate.saved && isIPLiteral(host))
        }
    }

    public static func noRouteMessage(mode: RouteMode, hostName: String) -> String {
        switch mode {
        case .local: return "\(hostName) isn't on this network. Settings › General › Connection is set to Same network only."
        case .tailscale: return "No Tailscale address is known for \(hostName). Settings › General › Connection is set to Tailscale only."
        case .auto: return "No address is known for \(hostName)."
        }
    }
}

public func pinnedSignalingURL(_ sealed: String, to address: String) -> String? {
    guard let parts = URLComponents(string: sealed), let port = parts.port, (1...65535).contains(port),
          let ip = splitHostAddress(address).flatMap({ canonicalLiteral($0.host) }), parts.host.flatMap(canonicalLiteral) == ip else { return nil }
    return "ws://\(ip.contains(":") ? "[\(ip)]" : ip):\(port)"
}

public func connectLabel(name: String?, address: String) -> String {
    guard let name, !name.isEmpty, name != address else { return address }
    return "\(name) (\(address))"
}

public enum ConnectFailure: LocalizedError, Equatable, Sendable {
    case badAddress(String)
    case noRoute(String)
    case notFound(String)
    case unreachable(String)
    case anotherMac
    case unproven(String)
    case forwarded(String)
    case noVideo(String)
    case answered(String, Int)
    case paused(String)
    case refused(String)
    case unpaired(String)

    public init(tokenReply: TokenReply, status: Int, label: String, paired: Bool) {
        switch tokenReply {
        case .unpaired(let why): self = .unpaired(why)
        case .ok: self = .unproven(label)
        case .refused(let why):
            switch status {
            case 200: self = .unproven(label)
            case 401, 403: self = paired ? .unproven(label) : .refused(why)
            case 429: self = .paused(why)
            default: self = .answered(label, status)
            }
        }
    }

    public var errorDescription: String? {
        switch self {
        case .badAddress(let a): return "\"\(a)\" isn't a host address. Use a name or IP, optionally with :port."
        case .noRoute(let why), .paused(let why), .refused(let why), .unpaired(let why): return why
        case .notFound(let mac):
            return "Couldn't find \(mac). Check the name, that the Mac is awake, and that both Macs are on the same network or on Tailscale."
        case .unreachable(let mac):
            return "Couldn't reach \(mac). Is Porthole sharing on that Mac? Check that it is awake and that both Macs are on the same network or on Tailscale."
        case .anotherMac:
            return "Another Porthole Mac answers at this address. If you reinstalled Porthole there, forget this Mac and pair again."
        case .unproven(let mac):
            return "\(mac) couldn't prove it is the Mac you paired with. Either that Mac no longer has this pairing, or another machine is using its address. To pair again, choose Connect to a Mac… and type the code that Mac shows on its own screen."
        case .forwarded(let mac):
            return "\(mac) couldn't prove it is the Mac you paired with. Porthole doesn't support addresses that a router forwards to a Mac. Install Tailscale on both Macs and connect to that Mac's Tailscale address."
        case .noVideo(let mac):
            return "\(mac) answered, but the video connection didn't start. Restart Porthole on that Mac, and check that its firewall allows Porthole."
        case .answered(let mac, let status):
            return "\(mac) answered with an error (HTTP \(status)). Restart Porthole on that Mac and try again."
        }
    }

    public var isFinal: Bool {
        switch self {
        case .badAddress, .refused, .unpaired: return true
        default: return false
        }
    }

    public var needsPairing: Bool {
        switch self {
        case .unproven, .unpaired: return true
        default: return false
        }
    }

    var weight: Int {
        switch self {
        case .notFound: return 0
        case .unreachable: return 1
        case .anotherMac: return 2
        case .unproven: return 4
        default: return 3
        }
    }
}

public enum HostSearch {
    public static func connect(plan: [RouteCandidate], label: String,
                               onTailscale: @Sendable () -> Bool,
                               resolve: @Sendable (String, TimeInterval) async -> [String],
                               challenge: @Sendable (RouteCandidate) async -> HelloProof.Answer,
                               connect: @Sendable (RouteCandidate) async throws -> Bool,
                               leave: @Sendable () async -> Void,
                               log: @Sendable (String) -> Void) async throws {
        var reason = ConnectFailure.notFound(label)
        func note(_ found: ConnectFailure, at address: String) {
            let failure = found == .unproven(label) && isPublicIPv4(address) ? .forwarded(label) : found
            if failure.weight >= reason.weight { reason = failure }
        }
        for candidate in plan {
            guard let (host, _) = splitHostAddress(candidate.address) else { continue }
            let found: [String]
            if let literal = canonicalLiteral(host) { found = [literal] } else { found = await resolve(host, candidate.budget) }
            for target in RoutePlan.targets(for: candidate, literals: RoutePlan.literals(found)) {
                func isAnotherMac(_ hello: HostHello?) -> Bool {
                    guard let expected = target.expectedID, let id = hello?.id, id != expected else { return false }
                    log("route: \(target.address) is another Mac now")
                    note(.anotherMac, at: target.address)
                    return true
                }
                let mustProve = target.mustProve || !onTailscale()
                if mustProve, case .unconfirmed(let hello) = await challenge(target) {
                    if isAnotherMac(hello) { continue }
                    log("route: \(target.address) \(hello == nil ? "didn't answer" : "couldn't prove it is this host")")
                    note(hello == nil ? .unreachable(label) : .unproven(label), at: target.address)
                    continue
                }
                do {
                    let endsWithTailscale = try await connect(target)
                    if mustProve || endsWithTailscale { return }
                    log("route: Tailscale stopped while connecting to \(target.address) without a proof; leaving it")
                    await leave()
                    note(.unreachable(label), at: target.address)
                } catch let failure as ConnectFailure {
                    if failure.needsPairing, !mustProve, case .unconfirmed(let hello) = await challenge(target), isAnotherMac(hello) { continue }
                    if failure.isFinal { throw failure }
                    log("route: \(target.address) failed: \(failure.localizedDescription)")
                    note(failure, at: target.address)
                }
            }
        }
        throw reason
    }
}

public enum RouteKind: String, Equatable, Sendable {
    case thisMac, sameNetwork, tailscale, tailscaleRelay, relayed, internet

    public var label: String {
        switch self {
        case .thisMac: return "This Mac"
        case .sameNetwork: return "Same network"
        case .tailscale: return "Tailscale"
        case .tailscaleRelay: return "Tailscale relay"
        case .relayed: return "Relayed"
        case .internet: return "Internet"
        }
    }
}

public struct RouteInfo: Equatable, Sendable {
    public var kind: RouteKind
    public var address: String?

    public init(kind: RouteKind, address: String?) {
        self.kind = kind; self.address = address
    }

    public var text: String {
        guard let address, !address.isEmpty else { return kind.label }
        return "\(kind.label) (\(address))"
    }

    public var menuTitle: String { "Connection: \(text)" }
}

public func sameIPv6Subnet(_ a: String?, _ b: String?) -> Bool {
    guard let a, let b, let x = parseIPv6(bareHost(a)), let y = parseIPv6(bareHost(b)) else { return false }
    guard !(x[0..<10].allSatisfy { $0 == 0 }) else { return false }
    return x[0..<8] == y[0..<8]
}

public func classifyRoute(remoteAddress: String?, remoteType: String?, localType: String?, localAddress: String? = nil,
                          tailscale: TailscaleStatus? = nil) -> RouteKind {
    if remoteType == "relay" || localType == "relay" { return .relayed }
    let address = remoteAddress.map(bareHost) ?? ""
    switch addressScope(address) {
    case .loopback: return .thisMac
    case .local: return .sameNetwork
    case .tailscale:
        guard let tailscale, parseDottedQuad(address) != nil || parseIPv6(address) != nil else { return .tailscale }
        guard let peer = tailscale.peer(withIP: address) else { return .internet }
        return peer.isRelayed ? .tailscaleRelay : .tailscale
    case .other:
        if remoteType == "host" && localType == "host" && sameIPv6Subnet(address, localAddress) { return .sameNetwork }
        return .internet
    }
}

public struct IceCandidateFacts: Equatable, Sendable {
    public var id: String?
    public var address: String?
    public var type: String?

    public init(id: String? = nil, address: String?, type: String?) {
        self.id = id; self.address = address; self.type = type
    }
}

public func routeInfo(remote: IceCandidateFacts?, local: IceCandidateFacts?, tailscale: TailscaleStatus? = nil) -> RouteInfo? {
    guard let remote, let address = remote.address, !address.isEmpty else { return nil }
    let kind = classifyRoute(remoteAddress: address, remoteType: remote.type, localType: local?.type, localAddress: local?.address, tailscale: tailscale)
    return RouteInfo(kind: kind, address: bareHost(address))
}

public func signalingRoute(address: String) -> RouteInfo? {
    guard let (host, _) = splitHostAddress(address) else { return nil }
    let kind: RouteKind
    switch addressScope(host) {
    case .loopback: kind = .thisMac
    case .local: kind = .sameNetwork
    case .tailscale: kind = .tailscale
    case .other: kind = .internet
    }
    return RouteInfo(kind: kind, address: bareHost(host))
}
