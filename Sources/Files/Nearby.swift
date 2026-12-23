import Combine
import CryptoKit
import Network
import SwiftUI

/// Sends files to and receives files from phones and computers running LocalSend, over the local network.
/// Follows the public protocol at github.com/localsend/protocol. Nothing is received without a click.
struct Peer: Codable, Equatable {
    var alias: String, version: String?, deviceModel: String?, deviceType: String?, fingerprint: String, port: Int?, `protocol`: String?,
        download: Bool?, announce: Bool?
}

struct Offer: Codable {
    struct File: Codable { var id: String, fileName: String, size: Int64, fileType: String, sha256: String? }
    var info: Peer, files: [String: File]
}

@MainActor
final class Nearby: ObservableObject {
    static let shared = Nearby()
    struct Device: Identifiable, Equatable {
        var id: String { peer.fingerprint }
        var peer: Peer, host: String, seen: Date
        var symbol: String {
            ["mobile": "iphone", "web": "globe", "server": "server.rack", "headless": "terminal"][peer.deviceType ?? ""] ?? "laptopcomputer"
        }
    }
    @Published private(set) var devices: [Device] = []
    @Published private(set) var status: String?
    @Published private(set) var progress: Double?
    @Published private(set) var running = false
    private var listener: NWListener?
    private var udp: Int32 = -1
    private var udpSource: DispatchSourceRead?
    private var identity: SecIdentity?
    private(set) var fingerprint = ""
    var port: UInt16 = 53317
    var folder: () -> URL = { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }
    /// Asks the person. The tests answer for themselves.
    var consent: (Offer, @escaping @MainActor (Bool) -> Void) -> Void = Nearby.askInNotch
    private var links: [ObjectIdentifier: Link] = [:]
    /// For the tests: only this Mac can connect, and nothing is announced.
    var alone = false
    static let api = "/api/localsend/v2/"

    private struct Session {
        let id: String, host: String
        var files: [String: (file: Offer.File, token: String)], done: [URL] = [], started = Date()
    }
    private var session: Session?
    private var asking = false

    var me: Peer {
        Peer(
            alias: Host.current().localizedName ?? "Mac", version: "2.0", deviceModel: "Mac", deviceType: "desktop",
            fingerprint: fingerprint, port: Int(port), protocol: "https", download: false, announce: nil)
    }

    // MARK: on and off

    /// Receiving stays on only with the switch. Looking for devices also works while the page is open.
    func update() { if Prefs.receiveNearby { start() } else { stop() } }
    func start() {
        guard !running else { return announce() }
        guard #available(macOS 15, *) else {
            status = "Needs macOS 15 or later"
            return
        }
        running = true
        Task { @MainActor in
            guard let i = await Certificate.load() else {
                running = false
                status = "Couldn’t make a certificate"
                return
            }
            guard running else { return }
            identity = i.0
            fingerprint = i.1
            listen()
            discover()
            announce()
        }
    }
    func stop() {
        running = false
        listener?.cancel()
        listener = nil
        links.values.forEach { $0.connection.cancel() }
        links = [:]
        udpSource?.cancel()
        udpSource = nil
        if udp >= 0 {
            close(udp)
            udp = -1
        }
        devices = []
        session = nil
        asking = false
    }
    private func listen() {
        guard let i = identity, let s = sec_identity_create(i) else { return }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, s)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let p = NWParameters(tls: tls, tcp: .init())
        p.allowLocalEndpointReuse = true
        if alone { p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!) }
        guard let l = alone ? try? NWListener(using: p) : try? NWListener(using: p, on: NWEndpoint.Port(rawValue: port)!) else {
            status = "Another app is using LocalSend’s port"
            return
        }
        l.newConnectionHandler = { c in MainActor.assumeIsolated { Nearby.shared.accept(c) } }
        l.stateUpdateHandler = { s in
            MainActor.assumeIsolated {
                if case .failed = s { Nearby.shared.status = "Another app is using LocalSend’s port. Quit LocalSend to receive here." }
            }
        }
        l.start(queue: .main)
        listener = l
    }

    // MARK: finding devices

    private func discover() {
        guard !alone else { return }
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, 4)
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, 4)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = UInt16(53317).bigEndian
        a.sin_addr.s_addr = INADDR_ANY
        guard
            withUnsafePointer(
                to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            ) == 0
        else {
            close(fd)
            return
        }
        var m = ip_mreq(imr_multiaddr: in_addr(s_addr: inet_addr("224.0.0.167")), imr_interface: in_addr(s_addr: INADDR_ANY))
        setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &m, socklen_t(MemoryLayout<ip_mreq>.size))
        udp = fd
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        s.setEventHandler { MainActor.assumeIsolated { Nearby.shared.heard() } }
        s.resume()
        udpSource = s
    }
    func announce(_ first: Bool = true) {
        guard udp >= 0 else { return }
        var p = me
        p.announce = first
        guard let d = try? JSONEncoder().encode(p) else { return }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = UInt16(53317).bigEndian
        a.sin_addr.s_addr = inet_addr("224.0.0.167")
        _ = d.withUnsafeBytes { b in
            withUnsafePointer(to: &a) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(udp, b.baseAddress, d.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        devices.removeAll { Date().timeIntervalSince($0.seen) > 90 }
    }
    private func heard() {
        var b = [UInt8](repeating: 0, count: 8192)
        var a = sockaddr_in()
        var n = socklen_t(MemoryLayout<sockaddr_in>.size)
        let c = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(udp, &b, b.count, 0, $0, &n) }
        }
        guard c > 0, let p = try? JSONDecoder().decode(Peer.self, from: Data(b[0..<c])), p.fingerprint != fingerprint else { return }
        let host = String(cString: inet_ntoa(a.sin_addr))
        met(p, host)
        guard p.announce == true else { return }
        Task { if (try? await self.post(p, host, "register", [:], JSONEncoder().encode(self.me)))?.0 != 200 { self.announce(false) } }
    }
    private func met(_ p: Peer, _ host: String) {
        guard !p.fingerprint.isEmpty, p.fingerprint != fingerprint, devices.count < 50 else { return }
        var p = p
        p.alias = String(PermissionAsk.visible(p.alias).prefix(40))
        let d = Device(peer: p, host: host, seen: Date())
        if let i = devices.firstIndex(where: { $0.id == d.id }) { devices[i] = d } else { devices.append(d) }
    }

    // MARK: receiving

    @MainActor private final class Link {
        let connection: NWConnection, host: String
        var parser = HTTPParser(), head: HTTPParser.Head?, body = Data(), file: FileHandle?, part: URL?, spec: Offer.File?, got: Int64 = 0,
            hash = SHA256(), failed: Int?
        init(_ c: NWConnection, _ h: String) {
            connection = c
            host = h
        }
    }

    private func accept(_ c: NWConnection) {
        guard links.count < 24, case .hostPort(let h, _) = c.endpoint else { return c.cancel() }
        let l = Link(c, Self.plain("\(h)"))
        links[ObjectIdentifier(l)] = l
        c.stateUpdateHandler = { s in
            MainActor.assumeIsolated {
                switch s {
                case .failed, .cancelled: Nearby.shared.drop(l)
                default: break
                }
            }
        }
        c.start(queue: .main)
        more(l)
    }
    nonisolated static func plain(_ h: String) -> String {
        let s = h.split(separator: "%").first.map(String.init) ?? h
        return s.hasPrefix("::ffff:") ? String(s.dropFirst(7)) : s
    }
    private func drop(_ l: Link) {
        try? l.file?.close()
        if let p = l.part { try? FileManager.default.removeItem(at: p) }
        l.file = nil
        l.part = nil
        links[ObjectIdentifier(l)] = nil
    }
    private func more(_ l: Link) {
        l.connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { d, _, end, e in
            MainActor.assumeIsolated {
                let me = Nearby.shared
                if let d { for v in l.parser.feed(d) { me.event(v, l) } }
                if end || e != nil { l.connection.cancel() } else { me.more(l) }
            }
        }
    }
    private func event(_ v: HTTPParser.Event, _ l: Link) {
        switch v {
        case .bad: respond(l, 400, close: true)
        case .head(let h):
            l.head = h
            l.body = Data()
            l.failed = nil
            if h.expect { l.connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent) }
            if h.method == "POST", h.path == Self.api + "upload" { l.failed = open(l, h) }
        case .body(let d):
            if let f = l.file {
                l.got += Int64(d.count)
                guard l.got <= l.spec!.size else {
                    l.failed = 400
                    try? f.close()
                    l.file = nil
                    return
                }  // more than was agreed to
                do {
                    try f.write(contentsOf: d)
                    l.hash.update(data: d)
                    if let s = session { progress = min(1, Double(l.got) / Double(max(1, s.files.values.reduce(0) { $0 + $1.file.size }))) }
                } catch {
                    l.failed = 500
                    try? f.close()
                    l.file = nil
                }
            } else if l.failed == nil {
                l.body.append(d)
                if l.body.count > 4_000_000 {
                    l.failed = 400
                    l.body = Data()
                }
            }
        case .end: finish(l)
        }
    }
    private func open(_ l: Link, _ h: HTTPParser.Head) -> Int? {
        guard let s = session, let id = h.query["fileId"], h.query["sessionId"] == s.id else {
            return h.query["sessionId"] == nil ? 400 : 403
        }
        guard s.host == l.host, let f = s.files[id], f.token == h.query["token"] else { return 403 }
        let u = folder().appendingPathComponent(".perch-\(UUID().uuidString).part")
        guard FileManager.default.createFile(atPath: u.path, contents: nil), let w = try? FileHandle(forWritingTo: u) else { return 500 }
        l.file = w
        l.part = u
        l.spec = f.file
        l.got = 0
        l.hash = SHA256()
        return nil
    }
    private func finish(_ l: Link) {
        guard let h = l.head else { return }
        let path = h.path.hasPrefix(Self.api) ? String(h.path.dropFirst(Self.api.count)) : ""
        if let f = l.failed {
            try? l.file?.close()
            l.file = nil
            if let p = l.part {
                try? FileManager.default.removeItem(at: p)
                l.part = nil
            }
            return respond(l, f, close: true)
        }
        switch (h.method, path) {
        case ("GET", "info"): respond(l, 200, try? JSONEncoder().encode(me))
        case ("POST", "register"):
            guard let p = try? JSONDecoder().decode(Peer.self, from: l.body) else { return respond(l, 400) }
            met(p, l.host)
            respond(l, 200, try? JSONEncoder().encode(me))
        case ("POST", "prepare-upload"): prepare(l)
        case ("POST", "upload"): save(l)
        case ("POST", "cancel"):
            if let s = session, s.host == l.host, h.query["sessionId"] == s.id {
                session = nil
                progress = nil
                Islands.shared.show(Toast(symbol: "xmark", title: "The sender cancelled"))
            }
            respond(l, 200)
        default: respond(l, 404)
        }
    }
    private func prepare(_ l: Link) {
        guard Prefs.receiveNearby else { return respond(l, 403) }
        guard var o = try? JSONDecoder().decode(Offer.self, from: l.body), !o.files.isEmpty, o.files.count <= 2000,
            o.files.values.allSatisfy({ $0.size >= 0 })
        else { return respond(l, 400) }
        if let s = session, s.host != l.host, Date().timeIntervalSince(s.started) < 600 { return respond(l, 409) }
        guard !asking else { return respond(l, 409) }
        o.info.alias = String(PermissionAsk.visible(o.info.alias).prefix(40))
        asking = true
        let offer = o
        consent(offer) { [weak self] ok in
            guard let self, self.asking else { return }
            self.asking = false
            guard ok, self.links[ObjectIdentifier(l)] != nil else { return self.respond(l, 403) }
            var s = Session(id: UUID().uuidString, host: l.host, files: [:])
            for (k, f) in offer.files { s.files[k] = (f, UUID().uuidString) }
            self.session = s
            let r: [String: Any] = ["sessionId": s.id, "files": s.files.mapValues(\.token)]
            self.respond(l, 200, try? JSONSerialization.data(withJSONObject: r))
        }
    }
    private func save(_ l: Link) {
        guard let p = l.part, let f = l.spec, let id = l.head?.query["fileId"], session != nil else { return respond(l, 403) }
        try? l.file?.close()
        l.file = nil
        l.part = nil
        let sum = l.hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard l.got == f.size, f.sha256 == nil || f.sha256!.lowercased() == sum else {
            try? FileManager.default.removeItem(at: p)
            return respond(l, 422)
        }
        let to = Self.free(folder().appendingPathComponent(Self.safe(f.fileName)))
        do { try FileManager.default.moveItem(at: p, to: to) } catch {
            try? FileManager.default.removeItem(at: p)
            return respond(l, 500)
        }
        // Treated like any download, so macOS checks apps before opening them.
        _ = "0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));\(appName);".withCString {
            setxattr(to.path, "com.apple.quarantine", $0, strlen($0), 0, 0)
        }
        session?.files[id] = nil
        session?.done.append(to)
        respond(l, 200)
        if let s = session, s.files.isEmpty {
            session = nil
            progress = nil
            Hub.shared.tray.add(s.done)
            Islands.shared.show(
                Toast(
                    symbol: "tray.and.arrow.down.fill",
                    title: s.done.count == 1 ? s.done[0].lastPathComponent : "\(s.done.count) files received", detail: "Saved in Downloads",
                    color: .green, tab: .files), for: 5)
        }
    }
    /// Only the last part of a name, never hidden, never a path.
    nonisolated static func safe(_ n: String) -> String {
        let s =
            PermissionAsk.visible(n).replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init)?
            .replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let t = String(s.drop { $0 == "." })
        let e = (t as NSString).pathExtension
        let b = (t as NSString).deletingPathExtension
        return t.isEmpty ? "File" : t.utf8.count > 200 ? String(b.prefix(60)) + (e.isEmpty ? "" : "." + e.prefix(12)) : t
    }
    nonisolated static func free(_ u: URL) -> URL {
        var r = u
        var n = 2
        let e = u.pathExtension
        let b = u.deletingPathExtension().lastPathComponent
        while FileManager.default.fileExists(atPath: r.path) {
            r = u.deletingLastPathComponent().appendingPathComponent("\(b) \(n)" + (e.isEmpty ? "" : "." + e))
            n += 1
        }
        return r
    }
    private func respond(_ l: Link, _ code: Int, _ body: Data? = nil, close: Bool = false) {
        let b = body ?? Data()
        let end = close || l.head?.close == true
        let h =
            "HTTP/1.1 \(code) \(HTTPURLResponse.localizedString(forStatusCode: code))\r\nContent-Type: application/json\r\nContent-Length: \(b.count)\r\nConnection: \(end ? "close" : "keep-alive")\r\n\r\n"
        l.connection.send(
            content: Data(h.utf8) + b, completion: .contentProcessed { [connection = l.connection] _ in if end { connection.cancel() } })
    }
    static func askInNotch(_ o: Offer, _ done: @escaping @MainActor (Bool) -> Void) {
        let size = ByteCountFormatter.string(fromByteCount: o.files.values.reduce(0) { $0 &+ $1.size }, countStyle: .file)
        let one = o.files.count == 1
        var t = Toast(
            symbol: "tray.and.arrow.down.fill", title: o.info.alias,
            detail: one ? "\(safe(o.files.values.first!.fileName)), \(size)" : "\(o.files.count) files, \(size)")
        var over = false
        func end(_ b: Bool) {
            guard !over else { return }
            over = true
            done(b)
        }
        t.choices = [Choice(title: "Decline") { end(false) }, Choice(title: "Accept") { end(true) }]
        Islands.shared.active?.close(animated: true)
        Islands.shared.show(t, for: 45)
        DispatchQueue.main.asyncAfter(deadline: .now() + 46) { MainActor.assumeIsolated { end(false) } }
    }

    // MARK: sending

    /// Accepts the device's own certificate only when it is the one it announced.
    private final class Trust: NSObject, URLSessionTaskDelegate {
        let print: String?
        let moved: (@Sendable (Int64) -> Void)?
        init(_ p: String?, _ m: (@Sendable (Int64) -> Void)? = nil) {
            print = p
            moved = m
        }
        func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge) async -> (
            URLSession.AuthChallengeDisposition, URLCredential?
        ) {
            guard c.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let t = c.protectionSpace.serverTrust,
                let leaf = (SecTrustCopyCertificateChain(t) as? [SecCertificate])?.first
            else { return (.cancelAuthenticationChallenge, nil) }
            let sum = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02X", $0) }.joined()
            return print == nil || print!.uppercased() == sum
                ? (.useCredential, URLCredential(trust: t)) : (.cancelAuthenticationChallenge, nil)
        }
        func urlSession(
            _ s: URLSession, task: URLSessionTask, didSendBodyData n: Int64, totalBytesSent t: Int64, totalBytesExpectedToSend e: Int64
        ) { moved?(t) }
    }
    private func request(_ p: Peer, _ host: String, _ path: String, _ q: [String: String]) -> URLRequest? {
        var u = URLComponents()
        u.scheme = p.protocol == "http" ? "http" : "https"
        u.host = host
        u.port = p.port ?? 53317
        u.path = Self.api + path
        if !q.isEmpty { u.queryItems = q.map { URLQueryItem(name: $0, value: $1) } }
        guard let l = u.url else { return nil }
        var r = URLRequest(url: l)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return r
    }
    private func post(_ p: Peer, _ host: String, _ path: String, _ q: [String: String], _ body: Data, wait: Double = 8) async throws -> (
        Int, Data
    ) {
        guard var r = request(p, host, path, q) else { throw URLError(.badURL) }
        r.timeoutInterval = wait
        let s = URLSession(configuration: .ephemeral, delegate: Trust(p.protocol == "http" ? nil : p.fingerprint), delegateQueue: nil)
        defer { s.finishTasksAndInvalidate() }
        let (d, a) = try await s.upload(for: r, from: body)
        return ((a as? HTTPURLResponse)?.statusCode ?? 0, d)
    }
    func send(_ urls: [URL], to d: Device) {
        guard progress == nil else { return }
        progress = 0
        status = "Waiting for \(d.peer.alias)"
        Task { @MainActor in
            defer { progress = nil }
            do { status = try await deliver(urls, d) } catch { status = "Couldn’t reach \(d.peer.alias)" }
        }
    }
    func deliver(_ urls: [URL], _ d: Device) async throws -> String {
        var files: [String: Offer.File] = [:]
        var from: [String: URL] = [:]
        for (i, u) in urls.enumerated() {
            let v = try u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey])
            guard v.isRegularFile == true else { return "Zip folders first, then send the ZIP" }
            let id = "f\(i)"
            files[id] = .init(
                id: id, fileName: u.lastPathComponent, size: Int64(v.fileSize ?? 0),
                fileType: v.contentType?.preferredMIMEType ?? "application/octet-stream", sha256: nil)
            from[id] = u
        }
        let (code, body) = try await post(
            d.peer, d.host, "prepare-upload", [:], JSONEncoder().encode(Offer(info: me, files: files)), wait: 90)
        switch code {
        case 200: break
        case 204: return "Sent"
        case 401: return "\(d.peer.alias) asks for a PIN. Turn that off in LocalSend first."
        case 403: return "\(d.peer.alias) declined"
        case 409: return "\(d.peer.alias) is busy"
        default: return "\(d.peer.alias) answered with an error (\(code))"
        }
        guard let j = try JSONSerialization.jsonObject(with: body) as? [String: Any], let sid = j["sessionId"] as? String,
            let tokens = j["files"] as? [String: String]
        else { return "\(d.peer.alias) gave an answer Perch doesn’t understand" }
        let total = Double(max(1, files.values.reduce(0) { $0 + $1.size }))
        var before: Int64 = 0
        for (id, token) in tokens.sorted(by: { $0.key < $1.key }) {
            guard let u = from[id], let f = files[id],
                var r = request(d.peer, d.host, "upload", ["sessionId": sid, "fileId": id, "token": token])
            else { continue }
            status = "Sending \(f.fileName)"
            r.timeoutInterval = 60
            r.setValue(f.fileType, forHTTPHeaderField: "Content-Type")
            let base = before
            let s = URLSession(
                configuration: .ephemeral,
                delegate: Trust(d.peer.protocol == "http" ? nil : d.peer.fingerprint) { n in
                    Task { @MainActor in Nearby.shared.progress = Double(base + n) / total }
                }, delegateQueue: nil)
            defer { s.finishTasksAndInvalidate() }
            let (_, a) = try await s.upload(for: r, fromFile: u)
            guard (a as? HTTPURLResponse)?.statusCode == 200 else { return "\(f.fileName) didn’t arrive" }
            before += f.size
        }
        return tokens.count == files.count ? "Sent to \(d.peer.alias)" : "Sent \(tokens.count) of \(files.count) files"
    }
}

/// The certificate other devices recognise this Mac by. Made once and kept in Perch's own folder.
enum Certificate {
    static func load() async -> (SecIdentity, String)? {
        let dir = Files.dir.appendingPathComponent("nearby")
        let p12 = dir.appendingPathComponent("id.p12")
        let fm = FileManager.default
        if !fm.fileExists(atPath: p12.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let k = dir.appendingPathComponent("k.pem").path
            let c = dir.appendingPathComponent("c.pem").path
            defer {
                try? fm.removeItem(atPath: k)
                try? fm.removeItem(atPath: c)
            }
            guard
                await Shell.run(
                    "/usr/bin/openssl",
                    [
                        "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "3650", "-subj", "/CN=Perch", "-keyout", k,
                        "-out", c,
                    ]
                ).code == 0,
                await Shell.run(
                    "/usr/bin/openssl", ["pkcs12", "-export", "-inkey", k, "-in", c, "-out", p12.path, "-passout", "pass:perch"]
                ).code == 0
            else { return nil }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p12.path)
        }
        guard #available(macOS 15, *), let d = try? Data(contentsOf: p12) else { return nil }
        var r: CFArray?
        guard
            SecPKCS12Import(d as CFData, [kSecImportExportPassphrase: "perch", kSecImportToMemoryOnly: true] as CFDictionary, &r)
                == errSecSuccess, let f = (r as? [[String: Any]])?.first, let any = f[kSecImportItemIdentity as String]
        else { return nil }
        let i = any as! SecIdentity
        var c: SecCertificate?
        guard SecIdentityCopyCertificate(i, &c) == errSecSuccess, let c else { return nil }
        return (i, SHA256.hash(data: SecCertificateCopyData(c) as Data).map { String(format: "%02X", $0) }.joined())
    }
}

struct NearbyTab: View {
    @ObservedObject private var near = Nearby.shared
    @ObservedObject private var tray = Hub.shared.tray
    @AppStorage("receiveNearby") private var receive = false
    private let tick = Timer.publish(every: 4, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(spacing: 8) {
            if near.devices.isEmpty {
                Empty(
                    symbol: "dot.radiowaves.left.and.right", title: "Looking for devices",
                    detail: "Open LocalSend on a phone or computer on the same Wi-Fi. It’s free for iPhone, Android, Windows and Linux.")
            } else {
                Rows {
                    ForEach(near.devices) { d in
                        Row(height: 48) {
                            Image(systemName: d.symbol).font(.system(size: 16)).frame(width: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.peer.alias).fontWeight(.semibold)
                                Text(d.peer.deviceModel ?? "LocalSend").font(.system(size: 12)).foregroundStyle(Look.dim)
                            }.lineLimit(1)
                            Spacer()
                            Pill(tray.files.isEmpty ? "Choose Files" : "Send \(tray.files.count) from Files") { pick(d) }
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                if let p = near.progress { Track(value: p) { _, _ in }.frame(width: 120).allowsHitTesting(false) }
                Text(near.status ?? "").font(.system(size: 12)).foregroundStyle(Look.dim).lineLimit(1)
                Spacer()
                Pill(receive ? "Receiving Is On" : "Turn On Receiving") {
                    receive.toggle()
                    if receive { near.start() }
                }
            }
        }
        .onAppear { near.start() }.onDisappear { if !receive { near.stop() } }.onReceive(tick) { _ in near.announce() }
    }
    private func pick(_ d: Nearby.Device) {
        if !tray.files.isEmpty { return near.send(tray.files, to: d) }
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        NSApp.activate(ignoringOtherApps: true)
        if p.runModal() == .OK { near.send(p.urls, to: d) }
    }
}
