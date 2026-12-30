import Foundation

public struct HTTPResponse {
    public var status: String
    public var contentType: String
    public var body: Data
    public var headers: [(String, String)]
    public var sendsBody: Bool

    public init(_ status: String, _ contentType: String, _ body: Data, headers: [(String, String)] = [], sendsBody: Bool = true) {
        self.status = status; self.contentType = contentType; self.body = body
        self.headers = headers; self.sendsBody = sendsBody
    }

    public init(_ status: String, _ contentType: String, _ text: String, headers: [(String, String)] = []) {
        self.init(status, contentType, Data(text.utf8), headers: headers)
    }

    public var head: String {
        var h = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\n"
        for (name, value) in headers { h += "\(name): \(value)\r\n" }
        return h + "X-Content-Type-Options: nosniff\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
    }

    public var serialized: Data {
        Data(head.utf8) + (sendsBody ? body : Data())
    }
}

public struct WebRoutes {
    public var password: String
    public var livekitPort: Int
    public var tokens: AccessToken
    public var webRoot: URL?
    public var suffix: () -> String
    public var pairing: PairingDesk?
    public var hostName: String
    public var trust: TrustStore?
    public var hostID: String?
    public var onPairRequest: ((PairRequester, String) -> Void)?
    public var onUnpair: ((PairedDevice) -> Void)?
    public var localSecret: String?
    public var localStatus: (() -> [String: Any])?
    public var shares: ShareLinkStore?
    public var guestControl: (() -> Bool)?
    public var resolveWindow: ((String) -> WindowPick)?
    public var shareAddresses: (() -> (lan: String?, tailnet: String?))?
    public var httpPort: UInt16 = HostConfig.defaultHTTPPort
    public var onSharesChanged: (() -> Void)?
    public var onUnshare: ((ShareLink) -> Void)?
    public var now: () -> Date = Date.init
    public var passwordThrottle: PasswordThrottle?
    public static let viewerTokenTTL: TimeInterval = 600

    public static let contentPolicy = "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; connect-src 'self' ws: http:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    static let pageHeaders = [("Content-Security-Policy", contentPolicy), ("Referrer-Policy", "same-origin")]
    public static let servedExtensions = [".js", ".css", ".png", ".webmanifest"]
    static let mutatingPaths: Set<String> = ["/pair", "/pair/start", "/pair/finish", "/pair/request", "/local/paircode", "/local/unpair", "/local/share", "/local/unshare"]

    public init(password: String, livekitPort: Int, tokens: AccessToken, webRoot: URL?,
                suffix: @escaping () -> String = { DeviceIdentity.makeID() }, pairing: PairingDesk? = nil, hostName: String = "Mac",
                trust: TrustStore? = nil, hostID: String? = nil) {
        self.password = password; self.livekitPort = livekitPort; self.tokens = tokens
        self.webRoot = webRoot; self.suffix = suffix
        self.pairing = pairing; self.hostName = hostName
        self.trust = trust; self.hostID = hostID
    }

    public func respond(to request: String, fromLoopback: Bool = false, source: String? = nil, acceptedOn: String? = nil) -> HTTPResponse {
        let lines = request.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return HTTPResponse("400 Bad Request", "text/plain", "bad request") }
        guard parts[0] == "GET" || parts[0] == "HEAD" else {
            return HTTPResponse("405 Method Not Allowed", "text/plain", "method not allowed", headers: [("Allow", "GET, HEAD")])
        }
        let target = String(parts[1])
        let hostLine = lines.dropFirst().first { $0.lowercased().hasPrefix("host:") }
        guard Self.hasValidEscapes(target), let comps = URLComponents(string: target),
              hostLine != nil || parts.count < 3 || parts[2] != "HTTP/1.1" else {
            return HTTPResponse("400 Bad Request", "text/plain", "bad request")
        }
        if parts[0] == "HEAD" && Self.mutatingPaths.contains(comps.path) {
            return HTTPResponse("405 Method Not Allowed", "text/plain", "method not allowed", headers: [("Allow", "GET")])
        }
        let hostHeader = hostLine.map { String($0.dropFirst(5)).trimmingCharacters(in: .whitespaces) } ?? ""
        let local = fromLoopback && isLocalHostHeader(hostHeader) && localSecret.map { secret in
            lines.dropFirst().contains { line in
                guard line.lowercased().hasPrefix(localRouteHeader.lowercased() + ":") else { return false }
                return constantTimeEqual(String(line.dropFirst(localRouteHeader.count + 1)).trimmingCharacters(in: .whitespaces), secret)
            }
        } == true
        var response = comps.path.hasPrefix("/local/") ? localRoute(comps, allowed: local) : route(comps, hostHeader: hostHeader, source: source ?? "unknown", acceptedOn: acceptedOn)
        if parts[0] == "HEAD" { response.sendsBody = false }
        return response
    }

    private func route(_ comps: URLComponents, hostHeader: String, source: String, acceptedOn: String?) -> HTTPResponse {
        let query = Dictionary((comps.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        switch comps.path {
        case "/", "/index.html":
            guard let root = webRoot, let html = try? Data(contentsOf: root.appendingPathComponent("index.html")) else {
                return HTTPResponse("500 Internal Server Error", "text/plain", "web viewer missing")
            }
            return HTTPResponse("200 OK", "text/html; charset=utf-8", html, headers: Self.pageHeaders)
        case "/token":
            if let share = query["share"] { return guestToken(share, hostHeader: hostHeader) }
            let triesPassword = !(query["pw"] ?? "").isEmpty
            if triesPassword, let paused = passwordThrottle?.secondsPaused(source) {
                let minutes = max(1, (paused + 59) / 60)
                return Self.json("429 Too Many Requests", ["error": "Too many wrong passwords from this computer. Try again in \(minutes) \(minutes == 1 ? "minute" : "minutes")."])
            }
            let trust = self.trust
            let proof = TokenProof.verify(query: query, secretHash: { id in trust?.devices().first { $0.id == id }?.secretHash })
            switch authorizeToken(query: query, password: password,
                                  verify: { id, _ in proof?.device == id ? trust?.devices().first { $0.id == id } : nil }) {
            case .refused:
                if triesPassword { passwordThrottle?.failed(source) }
                return HTTPResponse("403 Forbidden", "application/json", #"{"error":"wrong password"}"#)
            case .unpaired:
                if triesPassword { passwordThrottle?.failed(source) }
                return Self.json("403 Forbidden", ["error": "This Mac isn't paired with \(hostName) any more. Pair it again.", "unpaired": true])
            case .password:
                passwordThrottle?.succeeded(source)
                let body = viewerAnswer(identity: Self.viewerIdentity(name: query["name"], suffix: suffix()), host: Self.hostname(from: hostHeader))
                return HTTPResponse("200 OK", "application/json", (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
            case .device(let device):
                guard let host = Self.ownHost(acceptedOn: acceptedOn, lan: { shareAddresses?().lan }) else {
                    return Self.json("500 Internal Server Error", ["error": "\(hostName) can't tell which address this Mac reached it on. Connect to its local network or Tailscale address."])
                }
                let body = viewerAnswer(identity: pairedIdentity(name: query["name"], suffix: suffix(), device: device.id), host: host)
                guard let proof, let sealed = Sealed.sealJSON(body, key: proof.sealKey) else {
                    return HTTPResponse("500 Internal Server Error", "text/plain", "could not seal the token")
                }
                return Self.json("200 OK", ["sealed": sealed])
            }
        case "/hello":
            let hello = HostHello(name: hostName, version: portholeProtocolVersion, id: hostID)
            let trust = self.trust
            guard let proof = HelloProof.answer(query: query, hostHeader: hostHeader, hostID: hostID,
                                                secretHash: { id in trust?.devices().first { $0.id == id }?.secretHash },
                                                acceptedOn: acceptedOn),
                  var obj = (try? JSONSerialization.jsonObject(with: hello.json)) as? [String: Any] else {
                return HTTPResponse("200 OK", "application/json", hello.json)
            }
            obj["proof"] = proof
            return Self.json("200 OK", obj)
        case "/pair":
            return Self.json("400 Bad Request", ["error": "This copy of Porthole is too old to pair with \(hostName). Update it, or use the host's password."])
        case "/pair/start":
            return pairStart(device: query["device"] ?? "", share: query["v"] ?? "", source: source)
        case "/pair/finish":
            return pairFinish(device: query["device"] ?? "", name: query["name"], tag: query["tag"] ?? "", source: source)
        case "/pair/request":
            return pairRequest(device: query["device"] ?? "", name: query["name"], source: source)
        case "/favicon.ico":
            return HTTPResponse("204 No Content", "image/x-icon", Data())
        default:
            let name = String(comps.path.dropFirst())
            guard let root = webRoot, Self.isServable(name),
                  let body = try? Data(contentsOf: root.appendingPathComponent(name)) else {
                return HTTPResponse("404 Not Found", "text/plain", "not found")
            }
            return HTTPResponse("200 OK", Self.contentType(for: name), body)
        }
    }

    private func viewerAnswer(identity: String, host: String) -> [String: String] {
        ["url": "ws://\(host):\(livekitPort)", "token": tokens.make(identity: identity, room: "porthole", canPublish: false, ttl: Self.viewerTokenTTL)]
    }

    private func guestToken(_ token: String, hostHeader: String) -> HTTPResponse {
        guard let shares, let link = shares.verify(token) else {
            return Self.json("403 Forbidden", ["error": "This link has expired or was turned off. Ask for a new one.", "expired": true])
        }
        let ttl = min(Self.viewerTokenTTL, link.expires.timeIntervalSince(now()))
        guard ttl >= 1 else { return Self.json("403 Forbidden", ["error": "This link has expired. Ask for a new one.", "expired": true]) }
        let identity = GuestIdentity.make(link: link.id, suffix: suffix())
        let token = tokens.make(identity: identity, room: "porthole", canPublish: false, ttl: ttl)
        var guest: [String: Any] = ["link": link.id, "label": link.label, "control": RemoteControlSwitch.controlsAtOnce(link, switchOn: guestControl?() ?? false),
                                    "expires": ISO8601DateFormatter().string(from: link.expires), "host": hostName]
        if let w = link.window { guest["window"] = w }
        return Self.json("200 OK", ["url": "ws://\(Self.hostname(from: hostHeader)):\(livekitPort)", "token": token, "guest": guest])
    }

    public func mintShare(window target: String?, control: Bool, sound: Bool, wifiOnly: Bool, ttl: TimeInterval?) -> HTTPResponse {
        guard let shares else { return HTTPResponse("404 Not Found", "text/plain", "not found") }
        var window: UInt32?
        var label = ShareLinks.pickerLabel
        if let target, !target.trimmingCharacters(in: .whitespaces).isEmpty {
            switch resolveWindow?(target) ?? .none {
            case .found(let w):
                window = w.id
                label = w.portalTitle
            case .none:
                return Self.json("404 Not Found", ["error": "No shareable window matches \"\(target)\"."])
            case .ambiguous(let list):
                return Self.json("409 Conflict", ["error": "Several windows match \"\(target)\"; use the window ID.",
                                                  "matches": list.map { ["id": $0.id, "app": $0.app, "title": $0.title] }])
            }
        }
        guard let minted = shares.mint(window: window, label: label, control: control, sound: sound, ttl: ttl ?? ShareLinks.defaultTTL) else {
            return Self.json("500 Internal Server Error", ["error": "The host couldn't save the link."])
        }
        let addrs: (lan: String?, tailnet: String?) = shareAddresses?() ?? (nil, nil)
        let urls = ShareURLs.make(token: minted.token, window: window, lan: addrs.lan, tailnet: addrs.tailnet, port: httpPort, wifiOnly: wifiOnly)
        onSharesChanged?()
        var body = Self.linkJSON(minted.link)
        body["links"] = urls.map { ["kind": $0.kind, "url": $0.url] }
        body["allowRemoteControl"] = guestControl?() ?? false
        if urls.isEmpty { body["warning"] = wifiOnly ? "This Mac has no Wi-Fi or local network address." : "This Mac has no local network or tailnet address." }
        return Self.json("200 OK", body)
    }

    static func linkJSON(_ l: ShareLink) -> [String: Any] {
        var o: [String: Any] = ["id": l.id, "label": l.label, "control": l.control, "sound": l.allowsSound,
                                "expires": ISO8601DateFormatter().string(from: l.expires), "created": ISO8601DateFormatter().string(from: l.created)]
        if let w = l.window { o["window"] = w }
        return o
    }

    private func pairStart(device: String, share: String, source: String) -> HTTPResponse {
        guard let pairing, trust != nil else { return HTTPResponse("404 Not Found", "text/plain", "not found") }
        guard DeviceIdentity.isValidID(device) else { return Self.json("400 Bad Request", ["error": "That isn't a Porthole device ID."]) }
        switch pairing.start(device: device, viewerShare: share, source: source) {
        case .share(let h): return Self.json("200 OK", ["h": h, "host": hostName])
        case .refused(let outcome): return Self.json("403 Forbidden", ["error": pairMessage(outcome) ?? ""])
        case .invalid: return Self.json("400 Bad Request", ["error": "The pairing request was malformed."])
        }
    }

    private func pairFinish(device: String, name: String?, tag: String, source: String) -> HTTPResponse {
        guard let pairing, let trust else { return HTTPResponse("404 Not Found", "text/plain", "not found") }
        guard DeviceIdentity.isValidID(device) else { return Self.json("400 Bad Request", ["error": "That isn't a Porthole device ID."]) }
        let (outcome, key) = pairing.finish(device: device, tag: tag, source: source)
        guard outcome == .accepted, let key else { return Self.json("403 Forbidden", ["error": pairMessage(outcome) ?? ""]) }
        guard let secret = trust.pair(id: device, name: cleanDeviceName(name)) else {
            return Self.json("500 Internal Server Error", ["error": "The host couldn't save the pairing."])
        }
        var body: [String: Any] = ["secret": secret, "host": hostName]
        if let hostID { body["host_id"] = hostID }
        guard let sealed = Sealed.sealJSON(body, key: key) else { return HTTPResponse("500 Internal Server Error", "text/plain", "could not seal the pairing") }
        return Self.json("200 OK", ["sealed": sealed])
    }

    private func pairRequest(device: String, name: String?, source: String) -> HTTPResponse {
        guard let pairing, trust != nil else { return HTTPResponse("404 Not Found", "text/plain", "not found") }
        guard DeviceIdentity.isValidID(device) else { return Self.json("400 Bad Request", ["error": "That isn't a Porthole device ID."]) }
        let who = PairRequester(id: device, name: cleanDeviceName(name))
        switch pairing.request(from: who, source: source) {
        case .throttled:
            return Self.json("429 Too Many Requests", ["error": "Too many pairing requests. Wait a few minutes and try again."])
        case .busy(let seconds):
            return Self.json("409 Conflict", ["error": "Another Mac is pairing with \(hostName) right now. Try again in \(seconds) s, or choose Pair a New Viewer… on the host and enter that code."])
        case .paused(let seconds):
            let minutes = (seconds + 59) / 60
            return Self.json("429 Too Many Requests", ["error": "Too many wrong codes on \(hostName). Pairing requests are paused for \(minutes) \(minutes == 1 ? "minute" : "minutes"), or choose Pair a New Viewer… on the host and enter that code."])
        case .issued(let code):
            onPairRequest?(who, code)
            return Self.json("200 OK", ["requested": true, "host": hostName])
        case .same:
            return Self.json("200 OK", ["requested": true, "host": hostName])
        }
    }

    private func localRoute(_ comps: URLComponents, allowed: Bool) -> HTTPResponse {
        guard allowed, let pairing, let trust else { return HTTPResponse("404 Not Found", "text/plain", "not found") }
        let query = Dictionary((comps.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        switch comps.path {
        case "/local/share":
            return mintShare(window: query["window"], control: query["control"] == "1", sound: query["sound"] == "1", wifiOnly: query["wifi"] == "1",
                             ttl: query["ttl"].flatMap(TimeInterval.init))
        case "/local/shares":
            guard let shares else { return HTTPResponse("404 Not Found", "text/plain", "not found") }
            return Self.json("200 OK", ["links": shares.links().map(Self.linkJSON), "allowRemoteControl": guestControl?() ?? false])
        case "/local/unshare":
            guard let shares else { return HTTPResponse("404 Not Found", "text/plain", "not found") }
            let id = query["id"] ?? ""
            switch id == "all" ? shares.revokeAll() : shares.revoke(id: id) {
            case .revoked(let gone):
                for l in gone { onUnshare?(l) }
                onSharesChanged?()
                return Self.json("200 OK", id == "all" ? ["revoked": gone.count] : Self.linkJSON(gone[0]))
            case .notFound:
                return Self.json("404 Not Found", ["error": "No share link has the ID \"\(id)\"."])
            case .failed:
                return Self.json("500 Internal Server Error", ["error": ShareRevocation.failure])
            }
        case "/local/paircode":
            let current = pairing.currentOrIssue()
            var body: [String: Any] = ["code": current.code, "seconds": current.secondsLeft]
            if let who = current.requester { body["for"] = who.name; body["device"] = who.id }
            return Self.json("200 OK", body)
        case "/local/status":
            return Self.json("200 OK", localStatus?() ?? [:])
        case "/local/unpair":
            let who = query["who"] ?? ""
            switch trust.unpair(who) {
            case .found(let device):
                onUnpair?(device)
                return Self.json("200 OK", ["id": device.id, "name": device.name])
            case .none:
                return Self.json("404 Not Found", ["error": "No paired Mac matches \"\(who)\"."])
            case .ambiguous(let list):
                return Self.json("409 Conflict", ["error": "Several paired Macs match; use the device ID.",
                                                  "matches": list.map { ["id": $0.id, "name": $0.name] }])
            }
        default:
            return HTTPResponse("404 Not Found", "text/plain", "not found")
        }
    }

    static func json(_ status: String, _ obj: [String: Any]) -> HTTPResponse {
        HTTPResponse(status, "application/json", (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data())
    }

    public static func isServable(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("..") && !name.contains("/") && !name.contains("\\")
            && servedExtensions.contains { name.hasSuffix($0) && name.count > $0.count }
    }

    public static func hasValidEscapes(_ s: String) -> Bool {
        let u = Array(s.utf8)
        var i = 0
        while i < u.count {
            if u[i] == UInt8(ascii: "%") {
                guard i + 2 < u.count, isHex(u[i + 1]), isHex(u[i + 2]) else { return false }
                i += 3
            } else { i += 1 }
        }
        return true
    }

    private static func isHex(_ c: UInt8) -> Bool {
        (48...57).contains(c) || (65...70).contains(c) || (97...102).contains(c)
    }

    public static func viewerIdentity(name: String?, suffix: String) -> String {
        "\(ViewerIdentity.prefix)\(ViewerIdentity.cleanName(name))-\(suffix)"
    }

    public static func contentType(for name: String) -> String {
        if name.hasSuffix(".js") { return "text/javascript" }
        if name.hasSuffix(".css") { return "text/css" }
        if name.hasSuffix(".png") { return "image/png" }
        if name.hasSuffix(".webmanifest") { return "application/manifest+json" }
        return "application/octet-stream"
    }

    static func ownHost(acceptedOn address: String?, lan: () -> String?) -> String? {
        let host = bareHost(address ?? "")
        if let ip = parseDottedQuad(host) { return ip == 0 ? nil : host }
        guard let bytes = parseIPv6(host), bytes.contains(where: { $0 != 0 }) else { return nil }
        if let ip = mappedIPv4(bytes) { return ownHost(acceptedOn: dottedQuad(ip), lan: lan) }
        if bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80 { return lan() }
        return "[\(host)]"
    }

    public static func hostname(from header: String) -> String {
        if header.hasPrefix("[") {
            guard let end = header.firstIndex(of: "]"), header.distance(from: header.startIndex, to: end) > 1 else { return "127.0.0.1" }
            return String(header[...end])
        }
        let name = header.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return name.isEmpty ? "127.0.0.1" : name
    }
}
