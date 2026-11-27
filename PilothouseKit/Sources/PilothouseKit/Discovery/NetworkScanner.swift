import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Network)
import Network
#endif

/// A service found on the network.
public struct DiscoveredService: Sendable, Hashable, Identifiable {
    public var kind: ServiceKind
    public var url: String
    public var title: String
    public var version: String?
    /// Filled in when the service exposes it (Servarr apps with auth disabled for local addresses).
    public var apiKey: String?
    /// qBittorrent requires a username/password.
    public var needsLogin: Bool
    public var id: String { kind.rawValue + "|" + url }
}

/// Finds Servarr apps, Seerr and download clients on the local network:
/// a fast TCP probe over likely hosts and ports, then an HTTP fingerprint of each open port.
public enum NetworkScanner {
    /// Ports each service commonly listens on (defaults first).
    /// Ports each service commonly listens on (defaults first).
    public static func ports(for kind: ServiceKind) -> [Int] { kind.discoveryPorts }

    /// Hosts to scan: localhost, hosts already in use, and every address of the Mac's private /24 networks.
    public static func candidateHosts(extra: [String] = []) -> [String] {
        var hosts: [String] = []
        func add(_ h: String) { if !h.isEmpty, !hosts.contains(h) { hosts.append(h) } }
        add("127.0.0.1")
        extra.forEach(add)
        for prefix in localSubnetPrefixes() {
            for i in 1...254 { add("\(prefix).\(i)") }
        }
        return hosts
    }

    /// "192.168.1" style prefixes of active private IPv4 interfaces.
    public static func localSubnetPrefixes() -> [String] {
        var out: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            // Integer widths differ between Darwin and Glibc; normalise so this also builds on Linux (CI).
            let flags = Int32(truncatingIfNeeded: ptr.pointee.ifa_flags)
            guard (flags & Int32(IFF_UP)) != 0, (flags & Int32(IFF_LOOPBACK)) == 0,
                  let sa = ptr.pointee.ifa_addr, Int32(sa.pointee.sa_family) == AF_INET else { continue }
            #if canImport(Darwin)
            let saLen = socklen_t(sa.pointee.sa_len)
            #else
            let saLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            #endif
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, saLen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4 else { continue }
            let isPrivate = parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168)
            guard isPrivate else { continue }
            let prefix = "\(parts[0]).\(parts[1]).\(parts[2])"
            if !out.contains(prefix) { out.append(prefix) }
        }
        return out
    }

    /// Ports used to tell whether a host exists at all (an answer, even "refused", means it's alive).
    static let livenessPorts = [80, 443, 22, 445, 8080, 32400, 8096, 7878, 8989, 9696]

    /// Scan for the given kinds. Results stream as they are found.
    /// Phase 1 finds live hosts with a few probes each (dead addresses only cost one timeout per probe);
    /// phase 2 checks every candidate port on the live hosts only.
    public static func scan(kinds: [ServiceKind] = ServiceKind.allCases, extraHosts: [String] = [],
                            timeout: Double = 0.7, concurrency: Int = 256) -> AsyncStream<DiscoveredService> {
        AsyncStream { continuation in
            let task = Task {
                let hosts = candidateHosts(extra: extraHosts)
                let ports = Array(Set(kinds.flatMap(ports(for:)))).sorted()

                // Phase 1: liveness.
                var alive = Set(extraHosts)
                var openFound = Set<String>()   // "host:port" already known open
                let probes = hosts.filter { !alive.contains($0) }.flatMap { h in livenessPorts.map { (h, $0) } }
                for await (h, p, state) in run(probes, concurrency: concurrency, { h, p in (h, p, await probe(host: h, port: p, timeout: timeout)) }) {
                    if Task.isCancelled { break }
                    if state != .silent { alive.insert(h) }
                    if state == .open { openFound.insert("\(h):\(p)") }
                }

                // Phase 2: candidate ports on live hosts.
                let known = openFound
                var seen = Set<String>()
                let targets = hosts.filter(alive.contains).flatMap { h in ports.map { (h, $0) } }
                for await found in run(targets, concurrency: concurrency, { h, p -> [DiscoveredService] in
                    let open = known.contains("\(h):\(p)") ? true : await isOpen(host: h, port: p, timeout: timeout)
                    guard open else { return [] }
                    return await fingerprint(host: h, port: p, kinds: kinds, onlyUsualPorts: true)
                }) {
                    if Task.isCancelled { break }
                    for s in found where seen.insert(s.id).inserted { continuation.yield(s) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs `work` over targets with bounded concurrency, streaming results.
    private static func run<R: Sendable>(_ targets: [(String, Int)], concurrency: Int,
                                         _ work: @escaping @Sendable (String, Int) async -> R) -> AsyncStream<R> {
        AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: R.self) { group in
                    var iterator = targets.makeIterator()
                    func enqueue() -> Bool {
                        guard let (h, p) = iterator.next() else { return false }
                        group.addTask { await work(h, p) }
                        return true
                    }
                    for _ in 0..<concurrency { if !enqueue() { break } }
                    while let r = await group.next() {
                        if Task.isCancelled { group.cancelAll(); break }
                        continuation.yield(r)
                        _ = enqueue()
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public enum PortState: Sendable { case open, refused, silent }

    /// TCP probe distinguishing open, refused (host alive) and silent (no answer / unreachable).
    public static func probe(host: String, port: Int, timeout: Double) async -> PortState {
        #if canImport(Network)
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return .silent }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let gate = OnceGate()
        return await withCheckedContinuation { (c: CheckedContinuation<PortState, Never>) in
            @Sendable func finish(_ s: PortState) { if gate.claim() { conn.cancel(); c.resume(returning: s) } }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.open)
                case .waiting(let e), .failed(let e):
                    if case .posix(let code) = e, code == .ECONNREFUSED || code == .ECONNRESET { finish(.refused) } else { finish(.silent) }
                case .cancelled: finish(.silent)
                default: break
                }
            }
            conn.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(.silent) }
        }
        #else
        return await isOpen(host: host, port: port, timeout: timeout) ? .open : .silent
        #endif
    }

    /// TCP connect check with a hard timeout.
    public static func isOpen(host: String, port: Int, timeout: Double) async -> Bool {
        #if canImport(Network)
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return false }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let gate = OnceGate()
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: if gate.claim() { conn.cancel(); c.resume(returning: true) }
                case .failed, .cancelled, .waiting: if gate.claim() { conn.cancel(); c.resume(returning: false) }
                default: break
                }
            }
            conn.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if gate.claim() { conn.cancel(); c.resume(returning: false) }
            }
        }
        #else
        // Linux (CI): any HTTP answer means the port is open.
        guard let url = URL(string: "http://\(host):\(port)/") else { return false }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "HEAD"
        return (try? await session.data(for: req)) != nil
        #endif
    }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3
        cfg.timeoutIntervalForResource = 5
        cfg.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: cfg)
    }()

    private static func get(_ url: String) async -> (Int, Data)? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u)
        req.setValue("application/json, text/html", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else { return nil }
        return (http.statusCode, data)
    }

    /// Identify what runs on host:port.
    /// `onlyUsualPorts`: during a network scan, try a product's fingerprint only on the ports it normally uses (keeps the scan fast).
    public static func fingerprint(host: String, port: Int, kinds: [ServiceKind] = ServiceKind.allCases, onlyUsualPorts: Bool = false) async -> [DiscoveredService] {
        let base = "http://\(host):\(port)"
        var out: [DiscoveredService] = []
        func tryKind(_ k: ServiceKind) -> Bool { kinds.contains(k) && (!onlyUsualPorts || k.discoveryPorts.contains(port)) }

        // Servarr apps (Radarr / Sonarr / Prowlarr)
        if [.radarr, .sonarr, .prowlarr, .lidarr, .readarr].contains(where: tryKind),
           let (code, data) = await get(base + "/initialize.json"), code == 200,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["apiRoot"] != nil {
            let page = await get(base + "/").map { String(decoding: $0.1, as: UTF8.self) } ?? ""
            // Lidarr and Readarr share Prowlarr's /api/v1 root: name them by their page before guessing.
            let kind: ServiceKind? = page.contains("window.Radarr") || page.contains("<title>Radarr") ? .radarr
                : page.contains("window.Sonarr") || page.contains("<title>Sonarr") ? .sonarr
                : page.contains("window.Lidarr") || page.contains("<title>Lidarr") ? .lidarr
                : page.contains("window.Readarr") || page.contains("<title>Readarr") ? .readarr
                : page.contains("window.Prowlarr") || page.contains("<title>Prowlarr") ? .prowlarr
                : nil
            if let kind, kinds.contains(kind) {
                let urlBase = (json["urlBase"] as? String) ?? ""
                out.append(DiscoveredService(kind: kind, url: base + urlBase, title: (json["instanceName"] as? String) ?? kind.displayName,
                                             version: json["version"] as? String, apiKey: json["apiKey"] as? String, needsLogin: false))
            }
            return out
        }

        // Seerr / Jellyseerr / Overseerr
        if tryKind(.seerr), let (code, data) = await get(base + "/api/v1/settings/public"), code == 200,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["applicationTitle"] != nil {
            var version: String?
            if let (c2, d2) = await get(base + "/api/v1/status"), c2 == 200,
               let s = try? JSONSerialization.jsonObject(with: d2) as? [String: Any] { version = s["version"] as? String }
            out.append(DiscoveredService(kind: .seerr, url: base, title: (json["applicationTitle"] as? String) ?? "Seerr",
                                         version: version, apiKey: nil, needsLogin: false))
            return out
        }

        // Plex: /identity answers without a token.
        if tryKind(.plex), let (code, data) = await get(base + "/identity"), code == 200 {
            let xml = String(decoding: data.prefix(2048), as: UTF8.self)
            if xml.contains("machineIdentifier") {
                let version = xml.range(of: #"version="([^"]+)""#, options: .regularExpression).map { String(xml[$0].dropFirst(9).dropLast()) }
                out.append(DiscoveredService(kind: .plex, url: base, title: "Plex", version: version, apiKey: nil, needsLogin: true))
                return out
            }
        }

        // Jellyfin / Emby: public system info.
        if tryKind(.jellyfin) || tryKind(.emby),
           let (code, data) = await get(base + "/System/Info/Public"), code == 200,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let product = json["ProductName"] as? String {
            let kind: ServiceKind = product.localizedCaseInsensitiveContains("emby") ? .emby : .jellyfin
            if kinds.contains(kind) {
                out.append(DiscoveredService(kind: kind, url: base, title: (json["ServerName"] as? String) ?? kind.displayName,
                                             version: json["Version"] as? String, apiKey: nil, needsLogin: true))
                return out
            }
        }

        // Maintainerr: app status is public.
        if tryKind(.maintainerr), let (code, data) = await get(base + "/api/app/status"), code == 200,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["commitTag"] != nil || json["updateAvailable"] != nil {
            out.append(DiscoveredService(kind: .maintainerr, url: base, title: "Maintainerr", version: json["version"] as? String, apiKey: nil, needsLogin: false))
            return out
        }

        // Web apps recognised by their page: Bazarr, Ombi, Tautulli, Jackett (redirects to /UI/Login).
        if [.bazarr, .ombi, .tautulli, .jackett].contains(where: tryKind),
           let (code, data, resp) = await getResponse(base + "/"), code == 200 {
            let page = String(decoding: data.prefix(16_384), as: UTF8.self)
            let path = resp.url?.path ?? ""
            let kind: ServiceKind? = page.contains("window.Bazarr") || page.contains("<title>Bazarr") ? .bazarr
                : page.contains("<title>Ombi") ? .ombi
                : page.contains("Tautulli") ? .tautulli
                : path.hasPrefix("/UI/Login") || path.hasPrefix("/UI/Dashboard") || page.contains("Jackett") ? .jackett
                : nil
            if let kind, kinds.contains(kind) {
                out.append(DiscoveredService(kind: kind, url: base, title: kind.displayName, version: nil, apiKey: nil, needsLogin: false))
                return out
            }
        }

        // qBittorrent Web UI
        if tryKind(.qbittorrent), let (code, data) = await get(base + "/api/v2/app/version") {
            let body = String(decoding: data, as: UTF8.self)
            if code == 200, body.hasPrefix("v") || body.first?.isNumber == true, body.count < 24 {
                out.append(DiscoveredService(kind: .qbittorrent, url: base, title: "qBittorrent", version: body, apiKey: nil, needsLogin: false))
            } else if code == 403 || code == 401,
                      let page = await get(base + "/").map({ String(decoding: $0.1, as: UTF8.self) }), page.contains("qBittorrent") {
                out.append(DiscoveredService(kind: .qbittorrent, url: base, title: "qBittorrent", version: nil, apiKey: nil, needsLogin: true))
            }
            if !out.isEmpty { return out }
        }

        // Transmission RPC: 409 + session id without auth, 401 with a "Transmission" realm with auth.
        if tryKind(.transmission), let (code, _, resp) = await getResponse(base + "/transmission/rpc") {
            if code == 409, resp.value(forHTTPHeaderField: "X-Transmission-Session-Id") != nil {
                out.append(DiscoveredService(kind: .transmission, url: base, title: "Transmission", version: nil, apiKey: nil, needsLogin: false))
                return out
            }
            if code == 401, resp.value(forHTTPHeaderField: "WWW-Authenticate")?.contains("Transmission") == true {
                out.append(DiscoveredService(kind: .transmission, url: base, title: "Transmission", version: nil, apiKey: nil, needsLogin: true))
                return out
            }
        }

        // SABnzbd: `mode=version` answers without the API key.
        if tryKind(.sabnzbd), let (code, data) = await get(base + "/api?mode=version&output=json"), code == 200,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let v = json["version"] as? String {
            out.append(DiscoveredService(kind: .sabnzbd, url: base, title: "SABnzbd", version: v, apiKey: nil, needsLogin: false))
            return out
        }

        // NZBGet JSON-RPC.
        if tryKind(.nzbget), let (code, data, resp) = await getResponse(base + "/jsonrpc/version") {
            if code == 200, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let v = json["result"] as? String {
                out.append(DiscoveredService(kind: .nzbget, url: base, title: "NZBGet", version: v, apiKey: nil, needsLogin: false))
                return out
            }
            if code == 401, resp.value(forHTTPHeaderField: "WWW-Authenticate")?.contains("NZBGet") == true {
                out.append(DiscoveredService(kind: .nzbget, url: base, title: "NZBGet", version: nil, apiKey: nil, needsLogin: true))
                return out
            }
        }

        // Deluge web UI (always password-protected).
        if tryKind(.deluge), let (code, data) = await get(base + "/"), code == 200,
           String(decoding: data.prefix(4096), as: UTF8.self).contains("Deluge") {
            out.append(DiscoveredService(kind: .deluge, url: base, title: "Deluge", version: nil, apiKey: nil, needsLogin: true))
            return out
        }
        // rTorrent has no unauthenticated GET fingerprint (XML-RPC is POST-only); add it by hand.
        return out
    }

    private static func getResponse(_ url: String) async -> (Int, Data, HTTPURLResponse)? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u)
        req.setValue("application/json, text/html", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else { return nil }
        return (http.statusCode, data, http)
    }
}

/// Ensures a continuation is resumed once.
final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
