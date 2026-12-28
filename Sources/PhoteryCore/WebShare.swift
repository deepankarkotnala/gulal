import Foundation
import Network

/// Shows a gallery to phones in the same Wi-Fi, straight from this Mac. Nothing leaves the house, and it ends with the window.
///
/// It only answers with the files of one folder, and only to those who know the address with its secret part, which is in the QR code.
public final class WebShare: @unchecked Sendable {
    private let folder: URL, index: Data, secret: String
    private let queue = DispatchQueue(label: "photery.web", qos: .userInitiated), listener: NWListener
    private let received: @Sendable (_ who: String, _ photos: [Int]) -> Void
    private var open = 0

    /// `received` gets the favourites of one phone each time they change.
    public init(folder: URL, index: String, received: @escaping @Sendable (String, [Int]) -> Void) throws {
        self.folder = folder.standardizedFileURL.resolvingSymlinksInPath(); self.index = Data(index.utf8); self.received = received
        secret = String((0..<10).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! })
        let p = NWParameters.tcp; p.allowLocalEndpointReuse = true
        listener = try NWListener(using: p)
    }
    /// Begins to answer, and tells the address when it is ready. Nil if there is no network.
    public func start(_ ready: @escaping @Sendable (URL?) -> Void) {
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener.stateUpdateHandler = { [weak self] s in
            switch s {
            case .ready: if let self, let port = self.listener.port, let ip = WebShare.address() { ready(URL(string: "http://\(ip):\(port.rawValue)/\(self.secret)/")) } else { ready(nil) }
            case .failed: ready(nil)
            default: break
            }
        }
        listener.start(queue: queue)
    }
    public func stop() { listener.cancel() }

    /// This Mac's address in the home network, Wi-Fi or cable.
    static func address() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?, found: [(String, String)] = []
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var i = list
        while let a = i?.pointee {
            i = a.ifa_next
            guard let sa = a.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), a.ifa_flags & UInt32(IFF_UP) != 0, a.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 { found.append((String(cString: a.ifa_name), String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))) }
        }
        // "en" is Wi-Fi or cable; tunnels and virtual machines have other names. Self-assigned addresses lead nowhere.
        return found.filter { $0.0.hasPrefix("en") && !$0.1.hasPrefix("169.254") }.min { $0.0 < $1.0 }?.1
    }

    // MARK: Answering

    private func accept(_ c: NWConnection) {
        // A phone opens a handful at a time. Far more than that is no phone.
        guard open < 64 else { c.cancel(); return }
        open += 1
        c.stateUpdateHandler = { [weak self] s in if case .cancelled = s { self?.open -= 1 } else if case .failed = s { c.cancel() } }
        c.start(queue: queue)
        // Whoever says nothing doesn't keep the line busy.
        queue.asyncAfter(deadline: .now() + 60) { c.cancel() }
        read(c, Data())
    }
    private func read(_ c: NWConnection, _ so: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, done, e in
            guard let self, e == nil, let d, !d.isEmpty else { c.cancel(); return }
            let all = so + d
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { if all.count > 16_384 || done { c.cancel() } else { self.read(c, all) }; return }
            let head = String(decoding: all[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n"), first = (head.first ?? "").split(separator: " ").map(String.init)
            let length = head.dropFirst().first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            guard first.count == 3, length >= 0, length <= 65_536 else { self.send(c, 400); return }
            let body = all[end.upperBound...]
            if body.count < length { if done { c.cancel() } else { self.read(c, all) }; return }
            self.answer(c, first[0], first[1], Data(body.prefix(length)))
        }
    }
    private func answer(_ c: NWConnection, _ method: String, _ target: String, _ body: Data) {
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "", parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts[0].isEmpty, parts[1] == secret else { send(c, 404); return }
        let rest = Array(parts.dropFirst(2))
        switch (method, rest) {
        // Without the slash at the end, the page would look for its photos in the wrong place.
        case ("GET", []): send(c, 301, extra: "Location: /\(secret)/\r\n")
        case ("GET", [""]), ("GET", ["index.html"]): send(c, 200, index, "text/html; charset=utf-8", "Cache-Control: no-store\r\nContent-Security-Policy: default-src 'self' blob:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src 'self'\r\n")
        case ("POST", ["favourites"]):
            struct Hearts: Decodable { let who: String, photos: [Int] }
            guard let h = try? JSONDecoder().decode(Hearts.self, from: body), h.photos.count <= 20_000 else { send(c, 400); return }
            received(String(h.who.filter { $0.isLetter || $0.isNumber }.prefix(24)), h.photos); send(c, 200, Data("{}".utf8), "application/json", "Cache-Control: no-store\r\n")
        case ("GET", let r) where r.count == 2 && ["photos", "small"].contains(r[0]) && r[1].range(of: #"^\d{4,5}\.jpg$"#, options: .regularExpression) != nil:
            guard let d = try? Data(contentsOf: folder.appendingPathComponent(r[0]).appendingPathComponent(r[1]), options: .mappedIfSafe) else { send(c, 404); return }
            send(c, 200, d, "image/jpeg", "Cache-Control: private, max-age=86400\r\n")
        default: send(c, 404)
        }
    }
    private func send(_ c: NWConnection, _ code: Int, _ body: Data = Data(), _ type: String = "text/plain", _ extra: String = "") { send(c, code, body, type, extra: extra) }
    private func send(_ c: NWConnection, _ code: Int, _ body: Data = Data(), _ type: String = "text/plain", extra: String) {
        let name = [200: "OK", 301: "Moved Permanently", 400: "Bad Request", 404: "Not Found"][code] ?? "OK"
        let head = "HTTP/1.1 \(code) \(name)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n\(extra)Connection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + body, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}
