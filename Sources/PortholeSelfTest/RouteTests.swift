import Foundation
import PortholeCore

func routeTests() {
    routeModeTests()
    addressScopeTests()
    routeSightingTests()
    routeCandidateTests()
    routeClassifyTests()
    routeTrustTests()
    let yaml = liveKitConfigYAML(port: 7880, apiKey: "k", apiSecret: "s")
    check("livekit config: binds every interface so ICE offers LAN and Tailscale host candidates", yaml.contains("bind_addresses:\n  - \"\""))
    check("livekit config: no STUN lookup of a public IP", yaml.contains("use_external_ip: false"))
    expect("signaling route: a LAN address", signalingRoute(address: "10.0.1.52:7878"), RouteInfo(kind: .sameNetwork, address: "10.0.1.52"))
    expect("signaling route: the Tailscale address", signalingRoute(address: "100.101.102.103")?.text, "Tailscale (100.101.102.103)")
    expect("signaling route: a .local name", signalingRoute(address: "Mini.local")?.kind, .sameNetwork)
    expect("signaling route: nothing for a bad address", signalingRoute(address: ""), nil)
}

func routeTrustTests() {
    var t = ViewerTrust()
    t.remember(id: routeHostID, name: "Mac mini", address: "100.101.102.103")
    t.remember(id: "fedcba9876543210", name: "Other", address: "10.0.1.52")
    expect("viewer trust: addresses of a paired host", t.addresses(of: routeHostID), ["100.101.102.103"])
    expect("viewer trust: addresses of nobody", t.addresses(of: nil), [])
    expect("viewer trust: another host's LAN pairing is untouched by routing", t.host(forAddress: "10.0.1.52")?.id, "fedcba9876543210")
}

func routeModeTests() {
    expect("route mode: nothing stored means automatic", RouteMode.setting(nil), .auto)
    expect("route mode: stored local", RouteMode.setting("local"), .local)
    expect("route mode: stored tailscale", RouteMode.setting("tailscale"), .tailscale)
    expect("route mode: junk means automatic", RouteMode.setting("sideways"), .auto)
    expect("route mode: a stored non-string means automatic", RouteMode.setting(3), .auto)
    expect("route mode: parse accepts friendly words", ["Automatic", "LAN", "same-network", "TS", " tailscale "].map(RouteMode.parse),
           [.auto, .local, .local, .tailscale, .tailscale])
    expect("route mode: PORTHOLE_ROUTE wins over the setting", RouteMode.effective(setting: .auto, environment: ["PORTHOLE_ROUTE": "tailscale"]), .tailscale)
    expect("route mode: PORTHOLE_ROUTE=local", RouteMode.effective(setting: .tailscale, environment: ["PORTHOLE_ROUTE": "local"]), .local)
    expect("route mode: an unknown PORTHOLE_ROUTE keeps the setting", RouteMode.effective(setting: .local, environment: ["PORTHOLE_ROUTE": "x"]), .local)
    expect("route mode: no env keeps the setting", RouteMode.effective(setting: .local, environment: [:]), .local)
    expect("route mode: labels", RouteMode.allCases.map(\.label), ["Automatic", "Same network only", "Tailscale only"])
    let none = ViewerSettings(lookup: { _ in nil })
    expect("viewer settings: route is automatic by default", none.route, .auto)
    let ts = ViewerSettings(lookup: { $0 == "connection.route" ? "tailscale" : nil })
    expect("viewer settings: route read from connection.route", ts.route, .tailscale)
    expect("viewer settings: route stored under connection.route", (ts.stored["connection.route"] ?? nil) as? String, "tailscale")
    check("env flags: PORTHOLE_ROUTE is documented for the viewer", EnvFlags.all.contains { $0.name == "PORTHOLE_ROUTE" && $0.scope == "viewer" })
    check("env flags: porthole env lists PORTHOLE_ROUTE with its value",
          EnvFlags.render(EnvFlags.rows(environment: ["PORTHOLE_ROUTE": "local"], setOnly: true)).contains("PORTHOLE_ROUTE  local"))
}

func addressScopeTests() {
    let cases: [(String, AddressScope)] = [
        ("10.0.1.52", .local), ("192.168.1.20", .local), ("172.16.0.1", .local), ("172.31.255.255", .local),
        ("172.32.0.1", .other), ("172.15.0.1", .other), ("169.254.3.4", .local), ("Leos-Mac-mini.local", .local),
        ("mini.local.", .local), ("100.101.102.103", .tailscale), ("100.64.0.1", .tailscale), ("100.127.255.255", .tailscale),
        ("100.128.0.1", .other), ("100.63.255.255", .other), ("mini.tail1234.ts.net", .tailscale),
        ("fd7a:115c:a1e0::1234", .tailscale), ("[fd7a:115c:a1e0:ab12::1]", .tailscale), ("fd7a:115c:a1e1::1", .local),
        ("fe80::1%en0", .local), ("fd00::5", .local), ("2001:4860:4860::8888", .other), ("8.8.8.8", .other),
        ("127.0.0.1", .loopback), ("::1", .loopback), ("localhost", .loopback), ("::ffff:10.0.0.2", .local),
        ("example.com", .other), ("", .other),
    ]
    for (host, scope) in cases { expect("address scope: \(host)", addressScope(host), scope) }
}

let routeHostID = "0123456789abcdef"

func routeSightingTests() {
    var mini = BonjourTXT.host(serviceName: "mini", txt: BonjourTXT.make(name: "Mac mini", tailscaleIP: "100.101.102.103",
                                                                       localHost: "Leos-Mac-mini.local", id: routeHostID, lanIP: "10.0.1.52"))!
    expect("bonjour TXT: the LAN IP is advertised", BonjourTXT.make(name: "m", tailscaleIP: nil, localHost: nil, lanIP: "10.0.1.52")["ip"], "10.0.1.52")
    expect("bonjour TXT: a public IP is not advertised as LAN", BonjourTXT.make(name: "m", tailscaleIP: nil, localHost: nil, lanIP: "8.8.8.8")["ip"], nil)
    expect("bonjour host: the LAN IP is read back", mini.lanIP, "10.0.1.52")
    expect("bonjour host: a non-LAN ip in TXT is ignored", BonjourTXT.host(serviceName: "s", txt: ["v": "1", "host": "a.local", "ip": "100.101.102.103"])?.lanIP, nil)
    check("bonjour host: an ip alone is enough", BonjourTXT.host(serviceName: "s", txt: ["v": "1", "ip": "10.0.0.3"]) != nil)
    let other = BonjourTXT.host(serviceName: "other", txt: BonjourTXT.make(name: "Other", tailscaleIP: "100.70.0.9", localHost: "other.local",
                                                                         id: "fedcba9876543210", lanIP: "10.0.1.60"))!

    let seen = RoutePlan.sightings(of: routeHostID, in: [other, mini])
    expect("route sightings: the paired host by ID, only its LAN IP literal", seen.map(\.address), ["10.0.1.52"])
    check("route sightings: carry the host ID and its Tailscale IP", seen.allSatisfy { $0.id == routeHostID && $0.tailscaleIP == "100.101.102.103" })
    expect("route sightings: another host's ID is never used", RoutePlan.sightings(of: "aaaaaaaaaaaaaaaa", in: [other, mini]), [])
    expect("route sightings: without a paired ID nothing is used", RoutePlan.sightings(of: nil, in: [other, mini]), [])
    expect("route sightings: an addr: trust key counts as no ID", RoutePlan.sightings(of: "addr:100.101.102.103:7878", in: [mini]), [])
    expect("route sightings: a host's .local name is looked up even when it advertises an IP", RoutePlan.namesToResolve(of: routeHostID, in: [mini]), ["leos-mac-mini.local"])
    expect("route sightings: its name's address comes first, then the advertised one",
           RoutePlan.sightings(of: routeHostID, in: [mini], resolved: ["leos-mac-mini.local": "10.0.1.77"]).map(\.address), ["10.0.1.77", "10.0.1.52"])
    expect("route sightings: the same address twice is tried once",
           RoutePlan.sightings(of: routeHostID, in: [mini], resolved: ["leos-mac-mini.local": "10.0.1.52"]).map(\.address), ["10.0.1.52"])
    expect("route sightings: a name that leads off this network leaves the advertised address",
           RoutePlan.sightings(of: routeHostID, in: [mini], resolved: ["leos-mac-mini.local": "100.64.5.5"]).map(\.address), ["10.0.1.52"])
    var nameOnly = BonjourTXT.host(serviceName: "mini", txt: BonjourTXT.make(name: "Mac mini", tailscaleIP: nil, localHost: "Leos-Mac-mini.local", id: routeHostID))!
    expect("route sightings: only a .local name is looked up once", RoutePlan.namesToResolve(of: routeHostID, in: [nameOnly]), ["leos-mac-mini.local"])
    expect("route sightings: an unresolved .local name is never used as an address", RoutePlan.sightings(of: routeHostID, in: [nameOnly]), [])
    expect("route sightings: the resolved IP literal is used instead of the name",
           RoutePlan.sightings(of: routeHostID, in: [nameOnly], resolved: ["leos-mac-mini.local": "10.0.1.52"]).map(\.address), ["10.0.1.52"])
    expect("route sightings: a resolved address that isn't on this network is dropped",
           RoutePlan.sightings(of: routeHostID, in: [nameOnly], resolved: ["leos-mac-mini.local": "8.8.8.8"]), [])
    nameOnly.port = 9000
    expect("route sightings: a resolved IPv6 keeps brackets and port",
           RoutePlan.sightings(of: routeHostID, in: [nameOnly], resolved: ["leos-mac-mini.local": "fe80::1"]).map(\.address), ["[fe80::1]:9000"])
    mini.port = 9000
    expect("route sightings: a custom port is kept", RoutePlan.sightings(of: routeHostID, in: [mini]).first?.address, "10.0.1.52:9000")
    var saved = mini
    saved.viaBonjour = false
    expect("route sightings: only live Bonjour results count", RoutePlan.sightings(of: routeHostID, in: [saved]), [])
    check("ip literal: IPv4, IPv6 and bracketed", isIPLiteral("10.0.0.1") && isIPLiteral("fe80::1") && isIPLiteral("[fd00::1]"))
    check("ip literal: names are not", !isIPLiteral("mini.local") && !isIPLiteral("localhost") && !isIPLiteral(""))
}

func routeCandidateTests() {
    let lan = [LocalSighting(address: "10.0.1.52", id: routeHostID, tailscaleIP: "100.101.102.103"),
               LocalSighting(address: "[fe80::1]", id: routeHostID, tailscaleIP: "100.101.102.103")]
    let auto = RoutePlan.candidates(mode: .auto, saved: "100.101.102.103", hostID: routeHostID, local: lan, known: ["100.101.102.103"])
    expect("route plan auto: LAN IPv4, then LAN IPv6, then the saved Tailscale address", auto.map(\.address),
           ["10.0.1.52", "[fe80::1]", "100.101.102.103"])
    expect("route plan auto: short budgets for the LAN tries, 10 s for the last", auto.map(\.budget), [1.5, 1.5, 10])
    expect("route plan auto: the paired host ID is expected everywhere", auto.map(\.expectedID), [routeHostID, routeHostID, routeHostID])
    expect("route plan auto: LAN tries must prove themselves, the saved Tailscale address needn't", auto.map(\.mustProve), [true, true, false])
    expect("route plan auto: scopes", auto.map(\.scope), [.local, .local, .tailscale])

    let away = RoutePlan.candidates(mode: .auto, saved: "100.101.102.103", hostID: routeHostID, local: [], known: ["100.101.102.103"])
    expect("route plan auto away from home: only the saved address", away,
           [RouteCandidate(address: "100.101.102.103", scope: .tailscale, budget: 10, expectedID: routeHostID, saved: true)])

    let savedLAN = RoutePlan.candidates(mode: .auto, saved: "10.0.1.52", hostID: routeHostID, local: [], known: ["10.0.1.52", "100.101.102.103"])
    expect("route plan auto: a saved LAN address falls back to the known Tailscale address", savedLAN.map(\.address), ["10.0.1.52", "100.101.102.103"])
    expect("route plan auto: the saved LAN address gets the short budget", savedLAN.map(\.budget), [1.5, 10])
    expect("route plan auto: a saved LAN address and a known Tailscale address must both prove themselves", savedLAN.map(\.mustProve), [true, true])
    for address in ["mini.local", "mini", "mini.lan", "mini.example.com", "mini.tail1.ts.net", "localhost", "127.0.0.1", "10.0.1.52", "8.8.8.8", "100.128.0.1", "fd00::5"] {
        expect("route plan auto: a saved \(address) must prove itself",
               RoutePlan.candidates(mode: .auto, saved: address, hostID: routeHostID, local: [], known: []).map(\.mustProve), [true])
    }
    for address in ["100.101.102.103", "100.101.102.103:9000", "fd7a:115c:a1e0::1234", "[fd7a:115c:a1e0::1234]:9000"] {
        expect("route plan auto: a saved Tailscale address \(address) needn't",
               RoutePlan.candidates(mode: .auto, saved: address, hostID: routeHostID, local: [], known: []).map(\.mustProve), [false])
    }

    let dup = RoutePlan.candidates(mode: .auto, saved: "10.0.1.52", hostID: routeHostID, local: lan, known: [])
    expect("route plan: the saved address is not tried twice", dup.map { "\($0.address) \($0.saved)" },
           ["10.0.1.52 true", "[fe80::1] false", "100.101.102.103 false"])
    expect("route plan: the Tailscale IP seen in Bonjour is used after the LAN tries", dup.map(\.budget), [1.5, 1.5, 10])

    let pwOnly = RoutePlan.candidates(mode: .auto, saved: "100.101.102.103", hostID: nil, local: [LocalSighting(address: "10.0.1.52", id: "fedcba9876543210")], known: [])
    expect("route plan: without a paired ID only the saved address is tried", pwOnly.map(\.address), ["100.101.102.103"])
    let pwSaved = RoutePlan.candidates(mode: .auto, saved: "100.101.102.103", hostID: routeHostID, local: lan, known: ["100.101.102.103"], savedOnly: true)
    expect("route plan: a password viewer only ever uses the saved address", pwSaved.map(\.address), ["100.101.102.103"])
    expect("route plan: a password viewer in Same network only mode with a Tailscale address has nothing to try",
           RoutePlan.candidates(mode: .local, saved: "100.101.102.103", hostID: nil, local: lan, known: [], savedOnly: true), [])
    expect("route plan: known MagicDNS names are not tried as fallbacks (no IP to prove)",
           RoutePlan.candidates(mode: .auto, saved: "10.0.1.52", hostID: routeHostID, local: [], known: ["mini.tail1.ts.net"]).map(\.address), ["10.0.1.52"])

    let local = RoutePlan.candidates(mode: .local, saved: "100.101.102.103", hostID: routeHostID, local: lan, known: ["100.101.102.103"])
    expect("route plan same network only: LAN addresses, never Tailscale", local.map(\.address), ["10.0.1.52", "[fe80::1]"])
    expect("route plan same network only: the last try has 10 s", local.map(\.budget), [1.5, 10])
    expect("route plan same network only, away: nothing to try",
           RoutePlan.candidates(mode: .local, saved: "100.101.102.103", hostID: routeHostID, local: [], known: []), [])
    expect("route plan same network only: a saved LAN address is kept",
           RoutePlan.candidates(mode: .local, saved: "mini.local", hostID: nil, local: [], known: []).map(\.address), ["mini.local"])

    let ts = RoutePlan.candidates(mode: .tailscale, saved: "100.101.102.103", hostID: routeHostID, local: lan, known: [])
    expect("route plan Tailscale only: the saved Tailscale address, no LAN", ts.map(\.address), ["100.101.102.103"])
    let tsFromLAN = RoutePlan.candidates(mode: .tailscale, saved: "10.0.1.52", hostID: routeHostID, local: [], known: ["10.0.1.52", "100.101.102.103"])
    expect("route plan Tailscale only: a saved LAN address is swapped for the known Tailscale one", tsFromLAN.map(\.address), ["100.101.102.103"])
    check("route plan Tailscale only: that address must prove itself", tsFromLAN[0].mustProve)
    expect("route plan Tailscale only: MagicDNS names count",
           RoutePlan.candidates(mode: .tailscale, saved: "mini.tail1.ts.net", hostID: nil, local: [], known: []).map(\.address), ["mini.tail1.ts.net"])
    expect("route plan Tailscale only: nothing known means nothing to try",
           RoutePlan.candidates(mode: .tailscale, saved: "10.0.1.52", hostID: nil, local: [], known: []), [])
    expect("route plan: a bad saved address gives nothing", RoutePlan.candidates(mode: .auto, saved: "", hostID: nil, local: lan, known: []), [])
    let custom = RoutePlan.candidates(mode: .auto, saved: "10.0.1.52:9000", hostID: routeHostID,
                                      local: [LocalSighting(address: "10.0.1.53:9000", id: routeHostID, tailscaleIP: "100.101.102.103")], known: [])
    expect("route plan: the Bonjour Tailscale IP keeps the saved port", custom.map(\.address), ["10.0.1.53:9000", "10.0.1.52:9000", "100.101.102.103:9000"])

    check("route plan: the no-route message names the setting", RoutePlan.noRouteMessage(mode: .local, hostName: "Mac mini").contains("Same network only"))
    literalTests()
    hostSearchTests()
    connectFailureTests()
    helloProofTests()
}

func literalTests() {
    let forms: [(String, String?)] = [
        ("10.0.1.52", "10.0.1.52"), ("100.064.0.1", "100.64.0.1"), ("[FD00::0005]", "fd00::5"), ("fe80::1%en0", "fe80::1"),
        ("::ffff:10.0.0.2", "10.0.0.2"), ("::ffff:100.101.102.103", "100.101.102.103"), ("mini.local", nil), ("10.1", nil), ("", nil),
    ]
    for (given, want) in forms { expect("ip literal: \(given) is used as \(want ?? "a name")", canonicalLiteral(given), want) }
    expect("resolved addresses: IPv4 first, each once, no link-local IPv6 and nothing that isn't a literal",
           RoutePlan.literals(["fd00::5", "fe80::1%en0", "10.0.1.52", "10.0.1.52", "2001:db8::1", "10.0.1.53", "evil.example"]),
           ["10.0.1.52", "10.0.1.53", "fd00::5", "2001:db8::1"])

    let named = RouteCandidate(address: "mini.local:9000", scope: .local, budget: 10, expectedID: routeHostID, saved: true)
    let targets = RoutePlan.targets(for: named, literals: ["10.0.1.52", "fd00::5"])
    expect("route targets: a name becomes its addresses, with the port", targets.map(\.address), ["10.0.1.52:9000", "[fd00::5]:9000"])
    expect("route targets: they share the time", targets.map(\.budget), [5, 5])
    expect("route targets: the host ID is still expected", targets.map(\.expectedID), [routeHostID, routeHostID])
    let magic = RouteCandidate(address: "mini.tail1.ts.net", scope: .tailscale, saved: true)
    expect("route targets: a name that leads into Tailscale's range must still prove itself",
           RoutePlan.targets(for: magic, literals: ["100.64.5.5"]).map(\.mustProve), [true])
    let saved = RouteCandidate(address: "100.101.102.103", scope: .tailscale, saved: true)
    expect("route targets: the saved Tailscale address itself needn't", RoutePlan.targets(for: saved, literals: ["100.101.102.103"]).map(\.mustProve), [false])

    expect("signaling URL: the address that was dialled, with the sealed port", pinnedSignalingURL("ws://10.0.1.52:9001/x?y=1", to: "10.0.1.52:7878"), "ws://10.0.1.52:9001")
    let spellings: [(sealed: String, dialled: String)] = [
        ("[fd00::5]", "[fd00::5]:7878"), ("[fd00::5]", "fd00:0:0:0:0:0:0:5"), ("[FD00:0::0:5]", "[fd00::5]"), ("[fd00:0000:0000:0000:0000:0000:0000:0005]", "[fd00::5]:7878"),
    ]
    for (sealed, dialled) in spellings {
        expect("signaling URL: \(sealed) is the address dialled as \(dialled)", pinnedSignalingURL("ws://\(sealed):7880", to: dialled), "ws://[fd00::5]:7880")
    }
    expect("signaling URL: an IPv4-mapped spelling is the IPv4 address", pinnedSignalingURL("ws://[::ffff:10.0.1.52]:7880", to: "10.0.1.52"), "ws://10.0.1.52:7880")
    expect("signaling URL: a 0.1.0 host seals the Host header it was sent", ["10.0.1.52:7878", "100.101.102.103:7878", "[fd7a:115c:a1e0::9]:7878", "[2001:db8::52]", "10.0.1.52"].map {
        pinnedSignalingURL("ws://\(WebRoutes.hostname(from: $0)):7880", to: $0)
    }, ["ws://10.0.1.52:7880", "ws://100.101.102.103:7880", "ws://[fd7a:115c:a1e0::9]:7880", "ws://[2001:db8::52]:7880", "ws://10.0.1.52:7880"])
    for sealed in ["ws://10.0.1.53:7880", "ws://evil.example:7880", "ws://mini.local:7880", "wss://10.0.1.52@evil.example:7880", "ws://[fd00::5]:7880", "ws://:7880", "10.0.1.52:7880", ""] {
        for dialled in ["10.0.1.52", "100.101.102.103", "169.254.7.7"] {
            expect("signaling URL: \"\(sealed)\" isn't an answer from \(dialled)", pinnedSignalingURL(sealed, to: dialled), nil)
        }
    }
    expect("signaling URL: a sealed URL without a port is refused", pinnedSignalingURL("ws://10.0.1.52", to: "10.0.1.52"), nil)
    expect("signaling URL: a name is never a place to connect", pinnedSignalingURL("ws://10.0.1.52:7880", to: "mini.local"), nil)
}

private final class FakeNetwork: @unchecked Sendable {
    var names: [String: [String]] = [:]
    var honest: Set<String> = []
    var impostors: Set<String> = []
    var otherMacs: Set<String> = []
    var failing: [String: ConnectFailure] = [:]
    var resolved: [String] = []
    var challenged: [String] = []
    var used: [String] = []
    var left: [String] = []
    var onTailscale = true
    var stopsWhileConnecting = false

    func search(_ plan: [RouteCandidate]) -> ConnectFailure? {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var failure: ConnectFailure?
        Task.detached {
            do {
                try await HostSearch.connect(plan: plan, label: "Mini", onTailscale: { self.onTailscale }, resolve: { name, _ in
                    self.resolved.append(name)
                    return self.names[name] ?? []
                }, challenge: { c in
                    self.challenged.append(c.address)
                    let hello = HostHello(name: "Mini", version: 1, id: routeHostID)
                    if self.otherMacs.contains(c.address) { return .unconfirmed(HostHello(name: "Studio", version: 1, id: "fedcba9876543210")) }
                    if self.honest.contains(c.address) { return .confirmed(hello) }
                    return .unconfirmed(self.impostors.contains(c.address) ? hello : nil)
                }, connect: { c in
                    self.used.append(c.address)
                    if let f = self.failing[c.address] { throw f }
                    if self.stopsWhileConnecting { self.onTailscale = false }
                    return c.scope == .tailscale && self.onTailscale
                }, leave: { self.left.append(self.used.last ?? "") }, log: { _ in })
            } catch { failure = error as? ConnectFailure }
            done.signal()
        }
        done.wait()
        return failure
    }
}

func hostSearchTests() {
    func plan(_ saved: String, local: [LocalSighting] = [], known: [String] = []) -> [RouteCandidate] {
        RoutePlan.candidates(mode: .auto, saved: saved, hostID: routeHostID, local: local, known: known)
    }
    for name in ["mini.local", "mini", "mini.lan", "mini.example.com", "mini.tail1.ts.net"] {
        let net = FakeNetwork()
        net.names = [name: ["10.0.1.99"]]
        net.impostors = ["10.0.1.99"]
        expect("host search: \(name) leading to another machine stops with a plain message", net.search(plan(name)), .unproven("Mini"))
        expect("host search: nothing is asked of that machine but a proof (\(name))", net.used, [])
    }
    let poisoned = FakeNetwork()
    poisoned.names = ["mini.local": ["100.64.5.5"]]
    poisoned.impostors = ["100.64.5.5"]
    expect("host search: a name pointed at some Tailscale address isn't trusted", poisoned.search(plan("mini.local")), .unproven("Mini"))
    expect("host search: and that address is never used", poisoned.used, [])

    let good = FakeNetwork()
    good.names = ["mini.local": ["fd00::5", "10.0.1.99", "10.0.1.52"]]
    good.impostors = ["10.0.1.99"]
    good.honest = ["10.0.1.52", "[fd00::5]"]
    expect("host search: a name finds the address that proves itself", good.search(plan("mini.local")), nil)
    expect("host search: IPv4 is tried first and the name is looked up once", [good.challenged, good.resolved], [["10.0.1.99", "10.0.1.52"], ["mini.local"]])
    expect("host search: only the proven address is used, never the name", good.used, ["10.0.1.52"])

    let literal = FakeNetwork()
    literal.impostors = ["10.0.1.52"]
    expect("host search: a saved address that can't prove itself is not used", literal.search(plan("10.0.1.52")), .unproven("Mini"))
    expect("host search: a literal isn't looked up", [literal.used, literal.resolved], [[], []])

    for saved in ["203.0.113.9", "home.example.com", "203.0.113.9:9000"] {
        let router = FakeNetwork()
        router.names = ["home.example.com": ["203.0.113.9"]]
        router.impostors = ["203.0.113.9", "203.0.113.9:9000"]
        expect("host search: a public address that can't prove itself (\(saved)) is taken for a forwarded one", router.search(plan(saved)), .forwarded("Mini"))
        expect("host search: and isn't used (\(saved))", router.used, [])
    }
    let mixed = FakeNetwork()
    mixed.impostors = ["10.0.1.52", "203.0.113.9"]
    expect("host search: a local address that answers without a proof says more than a public one",
           mixed.search(plan("203.0.113.9", local: [LocalSighting(address: "10.0.1.52", id: routeHostID)])), .unproven("Mini"))
    let publicV6 = FakeNetwork()
    publicV6.impostors = ["[2001:db8::52]"]
    expect("host search: a public IPv6 address isn't forwarded, so pairing again can help", publicV6.search(plan("2001:db8::52")), .unproven("Mini"))
    let own = FakeNetwork()
    own.honest = ["203.0.113.9"]
    expect("host search: a public address the host itself has works", own.search(plan("203.0.113.9")), nil)
    let relayed = FakeNetwork()
    relayed.failing = ["100.101.102.103": .unproven("Mini")]
    expect("host search: a Tailscale address whose answer names another one is unproven", relayed.search(plan("100.101.102.103")), .unproven("Mini"))

    let fallback = FakeNetwork()
    fallback.impostors = ["10.0.1.52"]
    expect("host search: an impostor on this network doesn't block the saved Tailscale address",
           fallback.search(plan("100.101.102.103", local: [LocalSighting(address: "10.0.1.52", id: routeHostID)])), nil)
    expect("host search: which is used as it is, without a proof", [fallback.used, fallback.challenged], [["100.101.102.103"], ["10.0.1.52"]])
    let stopped = FakeNetwork()
    stopped.onTailscale = false
    stopped.impostors = ["100.101.102.103"]
    expect("host search: while this Mac isn't on Tailscale, a Tailscale address must prove itself too", stopped.search(plan("100.101.102.103")), .unproven("Mini"))
    expect("host search: and isn't used without a proof", stopped.used, [])
    stopped.honest = ["100.101.102.103"]
    expect("host search: with one it is", stopped.search(plan("100.101.102.103")), nil)
    let stopping = FakeNetwork()
    stopping.stopsWhileConnecting = true
    expect("host search: a session that began without a proof is left when Tailscale stops while connecting", stopping.search(plan("100.101.102.103")), .unreachable("Mini"))
    expect("host search: the video connection was up by then", [stopping.used, stopping.left], [["100.101.102.103"], ["100.101.102.103"]])
    let next = FakeNetwork()
    next.stopsWhileConnecting = true
    next.honest = ["100.101.102.104"]
    expect("host search: the search goes on after that", next.search(plan("100.101.102.103", known: ["100.101.102.104"])), nil)
    expect("host search: and an address that proves itself is kept", [next.challenged, next.used, next.left],
           [["100.101.102.104"], ["100.101.102.103", "100.101.102.104"], ["100.101.102.103"]])
    check("own Tailscale address: IPv4 or IPv6 on a tunnel", hasTailscaleAddress([("en0", "10.0.1.9"), ("utun4", "100.101.102.103")]) && hasTailscaleAddress([("utun4", "fd7a:115c:a1e0::9")]))
    check("own Tailscale address: none, or another VPN's", !hasTailscaleAddress([]) && !hasTailscaleAddress([("en0", "10.0.1.9"), ("utun4", "10.8.0.2"), ("utun0", "fe80::1%utun0")]))
    check("own Tailscale address: one a router handed out doesn't count", !hasTailscaleAddress([("en0", "100.101.102.103"), ("bridge100", "100.64.0.1")]))
    let knownTS = FakeNetwork()
    knownTS.impostors = ["100.64.5.5"]
    expect("host search: a Tailscale address heard on the network must prove itself",
           knownTS.search(plan("10.0.1.52", local: [LocalSighting(address: "10.0.1.53", id: routeHostID, tailscaleIP: "100.64.5.5")])), .unproven("Mini"))
    expect("host search: and isn't used without it", knownTS.used, [])

    let moved = FakeNetwork()
    moved.otherMacs = ["10.0.1.52"]
    let elsewhere = moved.search(plan("10.0.1.52"))
    expect("host search: another Porthole Mac at the old address is named as such", elsewhere, .anotherMac)
    check("host search: which keeps the retries going and the pairing", elsewhere?.isFinal == false && elsewhere?.needsPairing == false)
    expect("host search: that Mac is asked nothing but a proof", moved.used, [])
    moved.honest = ["100.101.102.103"]
    expect("host search: and the next address is used", moved.search(plan("10.0.1.52", known: ["100.101.102.103"])), nil)
    let studio = "10.0.1.52", quiet = "10.0.1.53", video = "10.0.1.54"
    let reasons = FakeNetwork()
    reasons.otherMacs = [studio]
    reasons.honest = [video]
    reasons.failing = [video: .noVideo("Mini")]
    func reason(_ addresses: [String]) -> ConnectFailure? {
        reasons.search(addresses.map { RouteCandidate(address: $0, scope: .local, expectedID: routeHostID) })
    }
    expect("host search: an address that doesn't answer hides that neither before nor after it", [reason([studio, quiet]), reason([quiet, studio])], [.anotherMac, .anotherMac])
    expect("host search: what the right Mac says matters more", [reason([studio, video]), reason([video, studio])], [.noVideo("Mini"), .noVideo("Mini")])
    let renumbered = FakeNetwork()
    renumbered.honest = ["10.0.1.77"]
    let stale = BonjourTXT.host(serviceName: "mini", txt: BonjourTXT.make(name: "Mini", tailscaleIP: nil, localHost: "mini.local", id: routeHostID, lanIP: "10.0.1.52"))!
    let found = RoutePlan.sightings(of: routeHostID, in: [stale], resolved: ["mini.local": "10.0.1.77"])
    expect("host search: a pairing saved by an old address finds the Mac's new one", renumbered.search(plan("10.0.1.52", local: found)), nil)
    expect("host search: once it has proven itself there", [renumbered.challenged, renumbered.used], [["10.0.1.77"], ["10.0.1.77"]])
    renumbered.honest = []
    renumbered.impostors = ["10.0.1.77"]
    expect("host search: an address the name leads to isn't used without a proof", renumbered.search(plan("10.0.1.52", local: found)), .unproven("Mini"))
    expect("host search: only the first run used it", renumbered.used, ["10.0.1.77"])
    let both = FakeNetwork()
    both.otherMacs = ["10.0.1.52"]
    both.impostors = ["10.0.1.53"]
    expect("host search: the right ID with a wrong proof still says so", both.search(plan("10.0.1.52", local: [LocalSighting(address: "10.0.1.53", id: routeHostID)])), .unproven("Mini"))
    for failure in [ConnectFailure.unpaired("Pair it again."), .unproven("Mini")] {
        let taken = FakeNetwork()
        taken.failing = ["100.101.102.103": failure]
        taken.otherMacs = ["100.101.102.103"]
        expect("host search: a saved Tailscale address that is another Mac's now is named as such too", taken.search(plan("100.101.102.103")), .anotherMac)
        taken.otherMacs = []
        taken.honest = ["100.101.102.103"]
        expect("host search: the paired Mac's own refusal stands", taken.search(plan("100.101.102.103")), failure)
        taken.honest = []
        expect("host search: and so does one without an ID", taken.search(plan("100.101.102.103")), failure)
    }

    let silent = FakeNetwork()
    silent.names = ["mini.local": ["10.0.1.52"]]
    expect("host search: no answer is unreachable, not unproven", silent.search(plan("mini.local")), .unreachable("Mini"))
    expect("host search: a name nobody knows", FakeNetwork().search(plan("mini.local")), .notFound("Mini"))
    let gone = FakeNetwork()
    gone.honest = ["10.0.1.52"]
    gone.failing = ["10.0.1.52": .unpaired("Pair it again.")]
    expect("host search: a refusal from the proven host ends the search", gone.search(plan("10.0.1.52", known: ["100.101.102.103"])), .unpaired("Pair it again."))
    expect("host search: no other address is tried after it", gone.challenged, ["10.0.1.52"])
    let broken = FakeNetwork()
    broken.honest = ["10.0.1.52", "100.101.102.103"]
    broken.failing = ["10.0.1.52": .noVideo("Mini")]
    expect("host search: a failed connection moves on to the next address", broken.search(plan("10.0.1.52", known: ["100.101.102.103"])), nil)
    expect("host search: in order", broken.used, ["10.0.1.52", "100.101.102.103"])
}

func connectFailureTests() {
    let all: [ConnectFailure] = [.notFound("Mini"), .unreachable("Mini"), .unproven("Mini"), .noVideo("Mini"), .answered("Mini", 500), .forwarded("Mini")]
    check("connect failure: every message names the Mac", all.allSatisfy { $0.localizedDescription.contains("Mini") })
    check("connect failure: unreachable uses the pairing wording", ConnectFailure.unreachable("Mini").localizedDescription.hasPrefix("Couldn't reach Mini. Is Porthole sharing on that Mac?"))
    check("connect failure: unproven says so", ConnectFailure.unproven("mini.local").localizedDescription.hasPrefix("mini.local couldn't prove it is the Mac you paired with."))
    expect("connect failure: only a refusal ends the retries", (all + [.anotherMac, .badAddress("x:"), .refused("no"), .unpaired("no")]).map(\.isFinal),
           [false, false, false, false, false, false, false, true, true, true])
    expect("connect failure: these two offer to pair again", (all + [.anotherMac, .unpaired("no")]).filter(\.needsPairing), [.unproven("Mini"), .unpaired("no")])
    check("connect failure: another Mac at the address says how to pair with a reinstalled one", ConnectFailure.anotherMac.localizedDescription.hasSuffix("forget this Mac and pair again."))
    let forwarded = ConnectFailure.forwarded("Mini").localizedDescription
    check("connect failure: a forwarded address suggests Tailscale and not pairing", forwarded.contains("Tailscale") && forwarded.contains("forwards") && !forwarded.contains("pair again"))
    expect("token failure: a 403 from the host is a refusal", ConnectFailure(tokenReply: .refused("wrong"), status: 403, label: "Mini", paired: false), .refused("wrong"))
    expect("token failure: no longer paired", ConnectFailure(tokenReply: .unpaired("gone"), status: 403, label: "Mini", paired: true), .unpaired("gone"))
    for status in [401, 403] {
        expect("token failure: a paired Mac refused with \(status) and no word about its pairing is unproven",
               ConnectFailure(tokenReply: .refused("wrong"), status: status, label: "Mini", paired: true), .unproven("Mini"))
    }
    expect("token failure: an answer that isn't sealed for us is unproven", ConnectFailure(tokenReply: .refused("x"), status: 200, label: "Mini", paired: false), .unproven("Mini"))
    expect("token failure: a pause says how long", ConnectFailure(tokenReply: .refused("Try again in 2 minutes."), status: 429, label: "Mini", paired: false), .paused("Try again in 2 minutes."))
    expect("token failure: any other status", ConnectFailure(tokenReply: .refused("x"), status: 500, label: "Mini", paired: false), .answered("Mini", 500))
    expect("connect label: a name with its address", connectLabel(name: "Studio", address: "100.101.102.103"), "Studio (100.101.102.103)")
    expect("connect label: no name, or the same", [connectLabel(name: nil, address: "mini.local"), connectLabel(name: "mini.local", address: "mini.local")], ["mini.local", "mini.local"])
}

func helloProofTests() {
    let secret = "s3cret-pairing"
    let device = ViewerCredential.device(id: "1111222233334444", secret: secret)
    let pw = ViewerCredential.password("hunter2")
    let nonce = HelloProof.makeNonce()
    check("hello proof: nonce is 32 lowercase hex", HelloProof.isValidNonce(nonce))
    check("hello proof: nonces differ", nonce != HelloProof.makeNonce())
    check("hello proof: bad nonces are refused", !HelloProof.isValidNonce("abc") && !HelloProof.isValidNonce(String(repeating: "G", count: 32)))
    expect("hello proof: device key is the secret's digest, as the host stores it", HelloProof.viewerKey(device), HelloProof.deviceKey(secretHash: secretDigest(secret)))
    expect("hello proof: a password is never a proof key", HelloProof.viewerKey(pw), nil)
    let known = HelloProof.proof(key: Data("k".utf8), nonce: String(repeating: "a", count: 32), hostID: routeHostID, address: "10.0.1.52")
    expect("hello proof: HMAC-SHA256 hex", known.count, 64)
    expect("hello proof: same inputs give the same proof", known,
           HelloProof.proof(key: Data("k".utf8), nonce: String(repeating: "a", count: 32), hostID: routeHostID, address: "[10.0.1.52]"))
    check("hello proof: the address is part of the proof", known != HelloProof.proof(key: Data("k".utf8), nonce: String(repeating: "a", count: 32), hostID: routeHostID, address: "10.0.1.53"))
    expect("hello proof: device query", HelloProof.url(hostAddress: "10.0.1.52", credential: device, nonce: nonce)?.absoluteString,
           "http://10.0.1.52:7878/hello?device=1111222233334444&nonce=\(nonce)")
    expect("hello proof: a password viewer never sends a challenge", HelloProof.url(hostAddress: "10.0.1.52", credential: pw, nonce: nonce), nil)

    let devices = ["1111222233334444": secretDigest(secret)]
    func ask(_ q: [String: String], header: String = "10.0.1.52:7878", acceptedOn: String? = "10.0.1.52") -> String? {
        HelloProof.answer(query: q, hostHeader: header, hostID: routeHostID, secretHash: { devices[$0] }, acceptedOn: acceptedOn)
    }
    let deviceProof = ask(["device": "1111222233334444", "nonce": nonce])
    check("hello proof: a paired device's proof verifies", HelloProof.verify(deviceProof, key: HelloProof.viewerKey(device), nonce: nonce, hostID: routeHostID, address: "10.0.1.52"))
    check("hello proof: it doesn't verify for another nonce",
          !HelloProof.verify(deviceProof, key: HelloProof.viewerKey(device), nonce: HelloProof.makeNonce(), hostID: routeHostID, address: "10.0.1.52"))
    check("hello proof: it doesn't verify for another host ID",
          !HelloProof.verify(deviceProof, key: HelloProof.viewerKey(device), nonce: nonce, hostID: "fedcba9876543210", address: "10.0.1.52"))
    check("hello proof: it doesn't verify with another secret",
          !HelloProof.verify(deviceProof, key: HelloProof.viewerKey(.device(id: "1111222233334444", secret: "x")), nonce: nonce, hostID: routeHostID, address: "10.0.1.52"))
    let viaName = ask(["device": "1111222233334444", "nonce": nonce], header: "Leos-Mac-mini.local:7878", acceptedOn: "leos-mac-mini.local")
    check("hello proof: asked on the .local name, even an address the host claims, the proof is refused",
          !HelloProof.verify(viaName, key: HelloProof.viewerKey(device), nonce: nonce, hostID: routeHostID, address: "Leos-Mac-mini.local"))
    let viaLocalhost = ask(["device": "1111222233334444", "nonce": nonce], header: "localhost:7878", acceptedOn: "localhost")
    check("hello proof: asked on localhost, the proof is refused",
          !HelloProof.verify(viaLocalhost, key: HelloProof.viewerKey(device), nonce: nonce, hostID: routeHostID, address: "localhost"))
    check("hello proof: a real proof for a name never verifies on the viewer",
          !HelloProof.verify(HelloProof.proof(key: HelloProof.viewerKey(device)!, nonce: nonce, hostID: routeHostID, address: "mini.local"),
                             key: HelloProof.viewerKey(device), nonce: nonce, hostID: routeHostID, address: "mini.local"))
    let unknownDevice = ask(["device": "9999888877776666", "nonce": nonce])
    check("hello proof: an unpaired device gets a proof that never verifies", unknownDevice?.count == 64
          && !HelloProof.verify(unknownDevice, key: HelloProof.viewerKey(device), nonce: nonce, hostID: routeHostID, address: "10.0.1.52"))
    let relayed = ask(["device": "1111222233334444", "nonce": nonce], header: "10.0.1.99:7878")
    check("hello proof: a request relayed through another address gets no usable proof",
          !HelloProof.verify(relayed, key: HelloProof.viewerKey(device), nonce: nonce, hostID: routeHostID, address: "10.0.1.99"))
    let mapped = ask(["device": "1111222233334444", "nonce": nonce], acceptedOn: "::ffff:10.0.1.52")
    check("hello proof: an IPv4 connection on a dual-stack socket still proves its IPv4 address",
          HelloProof.verify(mapped, key: HelloProof.viewerKey(device), nonce: nonce, hostID: routeHostID, address: "10.0.1.52"))
    let six = ask(["device": "1111222233334444", "nonce": nonce], header: "[fd00:0:0::52]:7878", acceptedOn: "fd00::52%en0")
    check("hello proof: IPv6 is compared as an address, not as text",
          HelloProof.verify(six, key: HelloProof.viewerKey(device), nonce: nonce, hostID: routeHostID, address: "fd00:0:0::52"))
    expect("hello proof: a password challenge gets no proof at all", ask(["pw": "0", "nonce": nonce]), nil)
    expect("hello proof: plain /hello gets no proof", ask([:]), nil)
    expect("hello proof: a bad nonce gets no proof", ask(["device": "1111222233334444", "nonce": "zz"]), nil)

    let body = { (proof: String?, id: String?) -> Data in
        var o: [String: Any] = ["app": "porthole", "name": "Mac mini", "version": 1]
        if let id { o["id"] = id }
        if let proof { o["proof"] = proof }
        return try! JSONSerialization.data(withJSONObject: o)
    }
    let mini = HostHello(name: "Mac mini", version: 1, id: routeHostID)
    let other = HostHello(name: "Mac mini", version: 1, id: "fedcba9876543210")
    expect("hello check: a good proof confirms",
           HelloProof.check(status: 200, body: body(deviceProof, routeHostID), credential: device, nonce: nonce, expectedID: routeHostID, address: "10.0.1.52"), .confirmed(mini))
    expect("hello check: a password viewer is never confirmed",
           HelloProof.check(status: 200, body: body(deviceProof, routeHostID), credential: pw, nonce: nonce, expectedID: nil, address: "10.0.1.52"), .unconfirmed(mini))
    expect("hello check: the right ID without a proof is not enough",
           HelloProof.check(status: 200, body: body(nil, routeHostID), credential: device, nonce: nonce, expectedID: routeHostID, address: "10.0.1.52"), .unconfirmed(mini))
    let wrongHost = HelloProof.check(status: 200, body: body(deviceProof, "fedcba9876543210"), credential: device, nonce: nonce, expectedID: routeHostID, address: "10.0.1.52")
    expect("hello check: another host ID is refused before the proof", wrongHost, .unconfirmed(other))
    expect("hello check: a proof made for another address is refused",
           HelloProof.check(status: 200, body: body(deviceProof, routeHostID), credential: device, nonce: nonce, expectedID: routeHostID, address: "10.0.1.60"), .unconfirmed(mini))
    expect("hello check: no answer", HelloProof.check(status: nil, body: nil, credential: device, nonce: nonce, expectedID: routeHostID, address: "x"), .unconfirmed(nil))
    expect("hello check: a 302 is no answer", HelloProof.check(status: 302, body: body(deviceProof, routeHostID), credential: device, nonce: nonce, expectedID: routeHostID, address: "10.0.1.52"), .unconfirmed(nil))
    passwordThrottleTests()
    helloRouteTests()
}

func passwordThrottleTests() {
    var now = Date(timeIntervalSince1970: 1_000)
    let t = PasswordThrottle(clock: { now })
    for _ in 0..<(GuessBudget.wrongPerPause - 1) { t.failed("10.0.0.9") }
    expect("password throttle: nine wrong passwords don't pause", t.secondsPaused("10.0.0.9"), nil)
    t.failed("10.0.0.9")
    expect("password throttle: the tenth pauses that source for a minute", t.secondsPaused("10.0.0.9"), 60)
    expect("password throttle: another source isn't paused", t.secondsPaused("10.0.0.10"), nil)
    now = now.addingTimeInterval(61)
    expect("password throttle: the pause runs out", t.secondsPaused("10.0.0.9"), nil)
    for _ in 0..<GuessBudget.wrongPerPause { t.failed("10.0.0.9") }
    expect("password throttle: the next pause is twice as long", t.secondsPaused("10.0.0.9"), 120)
    t.failed("10.0.0.11")
    t.succeeded("10.0.0.11")
    for _ in 0..<(GuessBudget.wrongPerPause - 1) { t.failed("10.0.0.11") }
    expect("password throttle: the right password clears the strikes", t.secondsPaused("10.0.0.11"), nil)

    var routes = WebRoutes(password: "pw-123", livekitPort: 7880, tokens: AccessToken(apiKey: "k", apiSecret: "s"), webRoot: nil, hostName: "Mini")
    routes.passwordThrottle = PasswordThrottle()
    func token(_ pw: String, from source: String) -> HTTPResponse {
        routes.respond(to: "GET /token?pw=\(pw) HTTP/1.1\r\nHost: 10.0.1.52:7878\r\n\r\n", source: source)
    }
    for _ in 0..<GuessBudget.wrongPerPause { _ = token("nope", from: "10.0.0.9") }
    let paused = token("pw-123", from: "10.0.0.9")
    check("token route: after ten wrong passwords that source gets 429, even with the right one",
          paused.status == "429 Too Many Requests" && (json(paused.body)?["error"] as? String)?.contains("Too many wrong passwords") == true)
    expect("token route: another source still gets a token", token("pw-123", from: "10.0.0.10").status, "200 OK")
    expect("token route: a share link isn't throttled by passwords",
           routes.respond(to: "GET /token?share=x HTTP/1.1\r\nHost: m\r\n\r\n", source: "10.0.0.9").status != "429 Too Many Requests", true)
}

func helloRouteTests() {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("porthole-hello-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let trust = TrustStore(directory: dir)
    guard let secret = trust.pair(id: "1111222233334444", name: "Air") else { check("hello route: pairing for the test", false); return }
    let routes = WebRoutes(password: "pw-123", livekitPort: 7880, tokens: AccessToken(apiKey: "k", apiSecret: "s"), webRoot: nil,
                           hostName: "Mini", trust: trust, hostID: routeHostID)
    let mini = HostHello(name: "Mini", version: portholeProtocolVersion, id: routeHostID)
    func get(_ path: String, host: String = "10.0.1.52:7878", acceptedOn: String? = "10.0.1.52") -> HTTPResponse {
        routes.respond(to: "GET \(path) HTTP/1.1\r\nHost: \(host)\r\n\r\n", acceptedOn: acceptedOn)
    }
    let plain = get("/hello")
    check("hello route: plain /hello still answers old viewers, without a proof",
          plain.status == "200 OK" && HostHello.parse(plain.body)?.id == routeHostID && json(plain.body)?["proof"] == nil)
    let nonce = HelloProof.makeNonce()
    let device = ViewerCredential.device(id: "1111222233334444", secret: secret)
    let answer = get("/hello?device=1111222233334444&nonce=\(nonce)")
    expect("hello route: a paired device gets a proof it can check",
           HelloProof.check(status: 200, body: answer.body, credential: device, nonce: nonce, expectedID: routeHostID, address: "10.0.1.52"), .confirmed(mini))
    let pwAnswer = get("/hello?pw=0&nonce=\(nonce)")
    check("hello route: a password challenge gets a plain /hello with no proof",
          pwAnswer.status == "200 OK" && HostHello.parse(pwAnswer.body)?.id == routeHostID && json(pwAnswer.body)?["proof"] == nil)
    let foreign = get("/hello?device=1111222233334444&nonce=\(nonce)", host: "10.0.1.99:7878")
    check("hello route: asked through an address that isn't the host's, the proof is useless",
          HelloProof.check(status: 200, body: foreign.body, credential: device, nonce: nonce, expectedID: routeHostID, address: "10.0.1.99") != .confirmed(mini))
    let otherInterface = get("/hello?device=1111222233334444&nonce=\(nonce)", acceptedOn: "192.168.64.1")
    check("hello route: only the address the request arrived on is proven",
          HelloProof.check(status: 200, body: otherInterface.body, credential: device, nonce: nonce, expectedID: routeHostID, address: "10.0.1.52") != .confirmed(mini))
    let noOwner = get("/hello?device=1111222233334444&nonce=\(nonce)", acceptedOn: nil)
    check("hello route: a host that can't tell its address proves nothing",
          HelloProof.check(status: 200, body: noOwner.body, credential: device, nonce: nonce, expectedID: routeHostID, address: "10.0.1.52") != .confirmed(mini))
}

func routeClassifyTests() {
    expect("route: a LAN host candidate is the same network", classifyRoute(remoteAddress: "10.0.1.52", remoteType: "host", localType: "host"), .sameNetwork)
    expect("route: link-local is the same network", classifyRoute(remoteAddress: "fe80::1", remoteType: "host", localType: "host"), .sameNetwork)
    expect("route: a .local name is the same network", classifyRoute(remoteAddress: "abc.local", remoteType: "host", localType: "host"), .sameNetwork)
    expect("route: a Tailscale IPv4 is Tailscale", classifyRoute(remoteAddress: "100.101.102.103", remoteType: "host", localType: "host"), .tailscale)
    expect("route: a Tailscale IPv6 is Tailscale", classifyRoute(remoteAddress: "fd7a:115c:a1e0::9", remoteType: "host", localType: "prflx"), .tailscale)
    expect("route: a relay candidate is relayed", classifyRoute(remoteAddress: "10.0.1.52", remoteType: "relay", localType: "host"), .relayed)
    expect("route: a local relay candidate is relayed", classifyRoute(remoteAddress: "100.101.102.103", remoteType: "host", localType: "relay"), .relayed)
    expect("route: a public address is the internet", classifyRoute(remoteAddress: "84.2.1.9", remoteType: "srflx", localType: "srflx"), .internet)
    expect("route: loopback is this Mac", classifyRoute(remoteAddress: "127.0.0.1", remoteType: "host", localType: "host"), .thisMac)

    let status = TailscaleStatus.parse(Data("""
    {"BackendState":"Running","TailscaleIPs":["100.70.0.2"],"Peer":{
      "a":{"HostName":"mini","DNSName":"mini.tail.ts.net.","OS":"macOS","TailscaleIPs":["100.101.102.103","fd7a:115c:a1e0::aa"],"Online":true,"CurAddr":"","Relay":"fra"},
      "b":{"HostName":"air","DNSName":"air.tail.ts.net.","OS":"macOS","TailscaleIPs":["100.80.1.1"],"Online":true,"CurAddr":"84.2.1.9:41641","Relay":"fra"}}}
    """.utf8))
    check("tailscale status: CurAddr and Relay are read", status?.peer(withIP: "100.101.102.103")?.relay == "fra" && status?.peer(withIP: "100.80.1.1")?.curAddr == "84.2.1.9:41641")
    expect("tailscale status: a peer is found by its IPv6", status?.peer(withIP: "fd7a:115c:a1e0::aa")?.hostName, "mini")
    expect("tailscale status: an unknown IP has no peer", status?.peer(withIP: "100.1.1.1")?.hostName, nil)
    expect("route: Tailscale through DERP is a Tailscale relay",
           classifyRoute(remoteAddress: "100.101.102.103", remoteType: "host", localType: "host", tailscale: status), .tailscaleRelay)
    expect("route: Tailscale with a direct CurAddr stays Tailscale",
           classifyRoute(remoteAddress: "100.80.1.1", remoteType: "host", localType: "host", tailscale: status), .tailscale)
    expect("route: a 100.64/10 address that isn't a tailnet peer is not Tailscale",
           classifyRoute(remoteAddress: "100.64.9.9", remoteType: "host", localType: "host", tailscale: status), .internet)
    expect("route: without a Tailscale status a 100.64/10 address is called Tailscale",
           classifyRoute(remoteAddress: "100.64.9.9", remoteType: "host", localType: "host"), .tailscale)
    expect("route: a tailnet peer by IPv6", classifyRoute(remoteAddress: "fd7a:115c:a1e0::aa", remoteType: "host", localType: "host", tailscale: status), .tailscaleRelay)
    expect("route: global IPv6 host to host on the same /64 is the same network",
           classifyRoute(remoteAddress: "2a01:4f8:1:2::52", remoteType: "host", localType: "host", localAddress: "2a01:4f8:1:2:aaaa::9"), .sameNetwork)
    expect("route: global IPv6 on another /64 is the internet",
           classifyRoute(remoteAddress: "2a01:4f8:1:2::52", remoteType: "host", localType: "host", localAddress: "2a01:4f8:1:3::9"), .internet)
    expect("route: same /64 through a server-reflexive candidate is not called the same network",
           classifyRoute(remoteAddress: "2a01:4f8:1:2::52", remoteType: "srflx", localType: "host", localAddress: "2a01:4f8:1:2::9"), .internet)
    check("route: IPv4-mapped addresses are not compared as a /64", !sameIPv6Subnet("::ffff:8.8.8.8", "::ffff:8.8.4.4"))
    expect("route info: the local candidate's address is used for the /64 check",
           routeInfo(remote: IceCandidateFacts(address: "2a01:4f8:1:2::52", type: "host"), local: IceCandidateFacts(address: "2a01:4f8:1:2::9", type: "host"))?.kind, .sameNetwork)
    check("tailscale status: older JSON without CurAddr still parses", TailscaleStatus.parse(Data(#"{"BackendState":"Running","Peer":{"a":{"HostName":"m","TailscaleIPs":["100.64.0.5"]}}}"#.utf8))?.peers.first?.isRelayed == false)

    let info = routeInfo(remote: IceCandidateFacts(address: "10.0.1.52", type: "host"), local: IceCandidateFacts(address: "10.0.1.40", type: "host"))
    expect("route info: text names the kind and the host's address", info?.text, "Same network (10.0.1.52)")
    expect("route info: menu title", info?.menuTitle, "Connection: Same network (10.0.1.52)")
    expect("route info: brackets and zones are dropped", routeInfo(remote: IceCandidateFacts(address: "[fe80::1%en0]", type: "host"), local: nil)?.address, "fe80::1")
    expect("route info: no remote candidate yet", routeInfo(remote: nil, local: nil), nil)
    expect("route info: an empty address is not a route", routeInfo(remote: IceCandidateFacts(address: "", type: "host"), local: nil), nil)
    expect("route info: kind labels", [RouteKind.sameNetwork, .tailscale, .tailscaleRelay, .relayed, .internet].map(\.label),
           ["Same network", "Tailscale", "Tailscale relay", "Relayed", "Internet"])
    expect("route info: text without an address", RouteInfo(kind: .relayed, address: nil).text, "Relayed")
}
