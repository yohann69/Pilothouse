import Foundation
import PilothouseKit

public struct FixtureRequest: Sendable {
    public var method: String
    /// Percent-decoded path without the query string.
    public var path: String
    public var query: [(String, String)]
    /// Header names are lowercased.
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, query: [(String, String)] = [], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method.uppercased(); self.path = path; self.query = query; self.headers = headers; self.body = body
    }

    /// Parses a request target such as `/api/v3/movie?apikey=x&page=1`.
    public init(method: String, target: String, headers: [String: String] = [:], body: Data = Data()) {
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = parts.first.map(String.init) ?? "/"
        self.init(method: method, path: rawPath.removingPercentEncoding ?? rawPath,
                  query: parts.count > 1 ? QueryNormalizer.parse(String(parts[1])) : [], headers: headers, body: body)
    }

    public func value(_ key: String) -> String? { query.first { $0.0 == key }?.1 }
}

public struct FixtureResponse: Sendable {
    public enum Action: Sendable { case respond, timeout, reset }
    public var status: Int
    public var headers: [(String, String)]
    public var body: Data
    public var action: Action
    public var delayMs: Int

    public init(status: Int = 200, contentType: String = "application/json", body: Data, headers: [(String, String)] = [],
                action: Action = .respond, delayMs: Int = 0) {
        self.status = status
        self.headers = [("Content-Type", contentType)] + headers
        self.body = body
        self.action = action
        self.delayMs = delayMs
    }

    public static func json(_ v: JSONValue, status: Int = 200) -> FixtureResponse {
        FixtureResponse(status: status, body: FixtureJSON.encode(v, pretty: false))
    }

    public static func text(_ s: String, status: Int = 200) -> FixtureResponse {
        FixtureResponse(status: status, contentType: "text/plain; charset=UTF-8", body: Data(s.utf8))
    }

    public var contentType: String { headers.first { $0.0 == "Content-Type" }?.1 ?? "" }
}

/// Something that can answer requests procedurally (huge dataset).
public protocol FixtureGenerator: Sendable {
    func respond(_ request: FixtureRequest) -> FixtureResponse?
}

/// Recorded responses for one service, loaded into memory with dates re-based.
public final class RouteStore: Sendable {
    public struct Entry: Sendable {
        public let route: Route
        public let body: Data
        let volatileFree: String
    }

    public let kind: FixtureKind
    let exact: [String: Entry]
    let byPath: [String: [Entry]]
    /// Routes whose path contains `*` (e.g. `/api/v1/movie/*/recommendations`), tried last.
    let globs: [Entry]

    public init(kind: FixtureKind, entries: [(Route, Data)]) {
        self.kind = kind
        var exact = [String: Entry]()
        var byPath = [String: [Entry]]()
        var globs = [Entry]()
        for (route, body) in entries {
            let vf = route.query == "*" ? "*" : QueryNormalizer.normalize(QueryNormalizer.parse(route.query), dropping: QueryNormalizer.volatileKeys)
            let e = Entry(route: route, body: body, volatileFree: vf)
            if route.path.contains("*") { globs.append(e); continue }
            let key = "\(route.method.uppercased()) \(route.path)?\(route.query)"
            if exact[key] == nil { exact[key] = e }
            byPath["\(route.method.uppercased()) \(route.path)", default: []].append(e)
        }
        self.exact = exact
        self.byPath = byPath
        self.globs = globs
    }

    /// Loads `routes.json` + `bodies/` from a service directory, shifting dates by `shift` days.
    public convenience init(directory: URL, shift: DateShifter = DateShifter(days: 0)) throws {
        let file = try JSONDecoder().decode(RouteFile.self, from: Data(contentsOf: directory.appendingPathComponent("routes.json")))
        var entries: [(Route, Data)] = []
        for r in file.routes {
            var data = try Data(contentsOf: directory.appendingPathComponent("bodies").appendingPathComponent(r.body))
            if r.contentType.contains("json"), shift.days != 0, let v = FixtureJSON.decode(data) {
                data = FixtureJSON.encode(shift.shift(v), pretty: false)
            }
            entries.append((r, data))
        }
        self.init(kind: file.kind, entries: entries)
    }

    public var routes: [Route] { byPath.values.flatMap { $0.map(\.route) } + globs.map(\.route) }

    /// Resolution order: exact query → query without volatile keys → `/<collection>/<id>` taken from
    /// a recorded collection → wildcard-query route for the path → glob-path route.
    public func lookup(_ req: FixtureRequest) -> Entry? {
        let q = QueryNormalizer.normalize(req.query)
        if let e = exact["\(req.method) \(req.path)?\(q)"] { return e }
        let candidates = byPath["\(req.method) \(req.path)"] ?? []
        let vf = QueryNormalizer.normalize(req.query, dropping: QueryNormalizer.volatileKeys)
        if let e = candidates.first(where: { $0.volatileFree == vf }) { return e }
        if req.method == "GET", let item = itemFromCollection(req.path) { return item }
        if let e = candidates.first(where: { $0.route.query == "*" }) { return e }
        return globs.first { $0.route.method.uppercased() == req.method && Glob.match($0.route.path, req.path) }
    }

    private func itemFromCollection(_ path: String) -> Entry? {
        guard let slash = path.lastIndex(of: "/"), let id = Int(path[path.index(after: slash)...]) else { return nil }
        let parent = String(path[..<slash])
        for e in byPath["GET \(parent)"] ?? [] {
            guard let v = FixtureJSON.decode(e.body) else { continue }
            let list = v.arrayValue ?? v["results"]?.arrayValue ?? v["records"]?.arrayValue ?? []
            if let hit = list.first(where: { $0["id"]?.intValue == id }) {
                return Entry(route: Route(path: path, body: e.route.body), body: FixtureJSON.encode(hit, pretty: false), volatileFree: "")
            }
        }
        return nil
    }
}

/// Answers HTTP requests for one service: faults, latency, qBittorrent session semantics, generators and recorded routes.
public final class FixtureEngine: Sendable {
    public let kind: FixtureKind
    public let store: RouteStore?
    public let generator: (any FixtureGenerator)?
    public let faults: [FixtureFault]
    public let delayMs: Int

    public init(kind: FixtureKind, store: RouteStore?, generator: (any FixtureGenerator)? = nil,
                faults: [FixtureFault] = [], delayMs: Int = 0) {
        self.kind = kind; self.store = store; self.generator = generator; self.faults = faults; self.delayMs = delayMs
    }

    public func respond(_ req: FixtureRequest) -> FixtureResponse {
        var r = resolve(req)
        let headerDelay = req.headers["x-fixture-delay"].flatMap { Int($0) } ?? 0
        r.delayMs += delayMs + max(0, headerDelay)
        r.headers.append(("X-Fixture-Service", kind.rawValue))
        return r
    }

    private func resolve(_ req: FixtureRequest) -> FixtureResponse {
        if let spec = req.headers["x-fixture-fault"], let f = FixtureFault.parse(spec) { return Self.response(for: f) }
        if let f = faults.first(where: { $0.matches(method: req.method, path: req.path) }) { return Self.response(for: f) }

        if kind == .qbittorrent, let r = qbittorrentSession(req) { return r }
        if let g = generator?.respond(req) { return g }
        if let e = store?.lookup(req) {
            return FixtureResponse(status: e.route.status, contentType: e.route.contentType, body: e.body)
        }
        if req.method != "GET" { return acceptWrite(req) }
        return .json(["message": .string("No fixture for \(req.method) \(req.path)")], status: 404)
    }

    /// qBittorrent: cookie login and the incremental `rid` protocol of `sync/*`.
    private func qbittorrentSession(_ req: FixtureRequest) -> FixtureResponse? {
        if req.path.hasSuffix("/auth/login") {
            return FixtureResponse(status: 200, contentType: "text/plain; charset=UTF-8", body: Data("Ok.".utf8),
                                   headers: [("Set-Cookie", "SID=fixture-session; HttpOnly; path=/")])
        }
        if req.path.hasSuffix("/auth/logout") { return .text("") }
        guard req.path.hasSuffix("/sync/maindata") || req.path.hasSuffix("/sync/torrentPeers") else { return nil }
        let rid = Int(req.value("rid") ?? "0") ?? 0
        if rid > 0 { return .json(["rid": .number(Double(rid + 1))]) }
        var first = req
        first.query = req.query.filter { $0.0 != "rid" } + [("rid", "0")]
        let resolved: FixtureResponse? = generator?.respond(first) ?? store?.lookup(first).map {
            FixtureResponse(status: $0.route.status, contentType: $0.route.contentType, body: $0.body)
        }
        guard let resolved else {
            return req.path.hasSuffix("/sync/torrentPeers")
                ? .json(["rid": 1, "full_update": true, "peers": [:]]) : nil
        }
        guard resolved.status == 200, var v = FixtureJSON.decode(resolved.body) else { return resolved }
        v["rid"] = 1
        v["full_update"] = true
        return .json(v)
    }

    /// Writes are accepted but never persisted: JSON bodies are echoed back (with an `id`) so clients that
    /// decode the updated resource keep working.
    private func acceptWrite(_ req: FixtureRequest) -> FixtureResponse {
        if kind == .qbittorrent { return .text("Ok.") }
        if var v = FixtureJSON.decode(req.body), v.objectValue != nil {
            if v["id"] == nil { v["id"] = 1 }
            if req.path.hasSuffix("/command") {
                v["commandName"] = v["name"]
                v["status"] = "queued"
                v["queued"] = .string(Date().formatted(.iso8601))
            }
            return .json(v)
        }
        return .json(.object([:]))
    }

    static func response(for f: FixtureFault) -> FixtureResponse {
        switch f.mode {
        case .timeout: return FixtureResponse(body: Data(), action: .timeout)
        case .reset: return FixtureResponse(body: Data(), action: .reset)
        case .malformed:
            return FixtureResponse(status: 200, body: Data(#"{"fixture":"malformed","records":[{"id":1,"title":"#.utf8))
        case .status:
            let code = f.status ?? 500
            let message = code == 401 ? "Unauthorized" : code == 403 ? "Forbidden" : code == 404 ? "NotFound" : "Injected fixture error"
            return .json(["message": .string(message), "fixture": "fault"], status: code)
        }
    }
}

// MARK: - Dataset

/// A loaded dataset: one engine per service with its port.
public struct FixtureDataset: Sendable {
    public var manifest: FixtureManifest
    public var services: [(entry: FixtureServiceEntry, engine: FixtureEngine)]

    /// Loads `<datasetDir>/manifest.json`. When `rebase` is true, recorded dates move from the manifest
    /// anchor to `now`. `extraFaults` and `delayMs` apply to every service (CLI options).
    public static func load(_ datasetDir: URL, rebase: Bool = true, now: Date = Date(),
                            extraFaults: [FixtureFault] = [], delayMs: Int = 0) throws -> FixtureDataset {
        let manifest = try FixtureManifest.load(from: datasetDir)
        let shiftDays = rebase ? DateShifter.parseAnchor(manifest.anchor).map { DateShifter.days(from: $0, to: now) } ?? 0 : 0
        let shift = DateShifter(days: shiftDays)
        var services: [(FixtureServiceEntry, FixtureEngine)] = []
        for entry in manifest.services {
            var store: RouteStore?
            if let dir = entry.dir {
                let url = datasetDir.appendingPathComponent(dir).standardizedFileURL
                if FileManager.default.fileExists(atPath: url.appendingPathComponent("routes.json").path) {
                    store = try RouteStore(directory: url, shift: shift)
                }
            }
            let generator = entry.generator.flatMap { Generators.make($0, kind: entry.kind, template: store, shift: shift, now: now) }
            let engine = FixtureEngine(kind: entry.kind, store: store, generator: generator,
                                       faults: extraFaults + (entry.faults ?? []), delayMs: delayMs + (entry.delayMs ?? 0))
            services.append((entry, engine))
        }
        return FixtureDataset(manifest: manifest, services: services)
    }

    public func engine(for kind: FixtureKind) -> FixtureEngine? { services.first { $0.entry.kind == kind }?.engine }
}
