import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// rTorrent over XML-RPC: ruTorrent's `/RPC2` mount or any SCGI-over-HTTP gateway at `/RPC2`
/// (nginx/lighttpd `scgi_pass`). Optional HTTP Basic auth.
public final class RTorrentClient: Sendable {
    public let http: HTTPClient
    let rpcPath: String

    public init(config: ServiceConfig) {
        let (c, path) = DownloadClientSupport.splitEndpoint(
            config, defaultPath: "/RPC2", suffixes: ["/RPC2", "/plugins/httprpc/action.php"])
        http = HTTPClient(config: c, authHeaders: DownloadClientSupport.basicAuth(config))
        rpcPath = path
    }

    @discardableResult
    public func call(_ method: String, _ params: [XMLRPCValue] = []) async throws -> XMLRPCValue {
        let (data, _) = try await http.send(.post, rpcPath, body: .raw(XMLRPC.request(method, params), contentType: "text/xml"))
        return try XMLRPC.parseResponse(data)
    }

    /// Runs several calls in one round trip (`system.multicall`), throwing the first fault.
    @discardableResult
    public func multicall(_ calls: [(String, [XMLRPCValue])]) async throws -> [XMLRPCValue] {
        guard !calls.isEmpty else { return [] }
        let list: [XMLRPCValue] = calls.map { .struct(["methodName": .string($0.0), "params": .array($0.1)]) }
        let results = try await call("system.multicall", [.array(list)]).arrayValue ?? []
        return try results.map { r in
            if case .struct(let m) = r {
                throw XMLRPCFault(code: m["faultCode"]?.intValue ?? 0, message: m["faultString"]?.stringValue ?? "fault")
            }
            return r[0] ?? r
        }
    }

    /// `d.multicall2` columns, in order.
    public static let fields: [String] = [
        "d.hash=", "d.name=", "d.state=", "d.is_active=", "d.complete=", "d.is_hash_checking=", "d.size_bytes=",
        "d.completed_bytes=", "d.up.total=", "d.down.rate=", "d.up.rate=", "d.ratio=", "d.peers_complete=",
        "d.peers_accounted=", "d.custom1=", "d.directory=", "d.load_date=", "d.timestamp.finished=", "d.priority=",
        "d.message=", "d.left_bytes=", "d.is_open=", "d.hashing="
    ]
}

/// rTorrent behind the download-client family contract. The label is `d.custom1`, URL-encoded
/// like ruTorrent does, and maps to `category`.
public struct RTorrentDownloadProvider: DownloadClientProvider {
    public let client: RTorrentClient
    public var kind: ServiceKind { .rtorrent }
    public var capabilities: DLCapabilities {
        [.pauseResume, .pauseAll, .deleteWithData, .recheck, .reannounce, .categories, .priority, .globalLimits,
         .files, .filePriority, .addURL, .addFile]
    }

    public init(client: RTorrentClient) { self.client = client }
    public init(config: ServiceConfig) { client = RTorrentClient(config: config) }

    // MARK: Mapping

    public static func state(started: Bool, active: Bool, complete: Bool, hashing: Bool, downRate: Int = 0, peers: Int = 0) -> DLState {
        if hashing { return .checking }
        if !started || !active { return complete ? .completed : .paused }
        if complete { return .seeding }
        return downRate == 0 && peers == 0 ? .stalled : .downloading
    }

    /// d.priority: 0 off, 1 low, 2 normal, 3 high → -2…1.
    static func priority(_ p: Int) -> Int { p - 2 }
    static func rtPriority(_ p: Int) -> Int { p < 0 ? 1 : p == 0 ? 2 : 3 }

    static func decodeLabel(_ s: String) -> String? {
        guard !s.isEmpty else { return nil }
        return s.removingPercentEncoding ?? s
    }
    static func encodeLabel(_ s: String) -> String { QueryEncoding.encode(s) }

    public static func item(_ row: [XMLRPCValue]) -> DLItem {
        func s(_ i: Int) -> String { row[safe: i]?.stringValue ?? "" }
        func n(_ i: Int) -> Int64 { row[safe: i]?.int64Value ?? 0 }
        let started = n(2) == 1, active = n(3) == 1, complete = n(4) == 1, hashing = n(5) != 0 || n(22) != 0
        let size = n(6), done = n(7)
        let downRate = Int(n(9)), peers = Int(n(13))
        let left = n(20)
        let message = s(19)
        let rawState = hashing ? "hashing" : !started ? "stopped" : !active ? "paused" : complete ? "seeding" : "downloading"
        return DLItem(
            id: s(0), name: s(1), protocol: .torrent,
            state: state(started: started, active: active, complete: complete, hashing: hashing, downRate: downRate, peers: peers),
            rawState: rawState, progress: size > 0 ? Double(done) / Double(size) : 0, size: size, downloaded: done,
            uploaded: n(8), downloadSpeed: downRate, uploadSpeed: Int(n(10)),
            eta: downRate > 0 && left > 0 ? TimeInterval(left / Int64(downRate)) : nil,
            ratio: Double(n(11)) / 1000, seeds: Int(n(12)), peers: peers, category: decodeLabel(s(14)),
            savePath: DownloadClientSupport.nonEmpty(s(15)), addedAt: DownloadClientSupport.date(Double(n(16))),
            completedAt: DownloadClientSupport.date(Double(n(17))), priority: priority(Int(n(18))),
            errorMessage: DownloadClientSupport.nonEmpty(message), infoHash: s(0).uppercased())
    }

    // MARK: Reading

    public func items() async throws -> [DLItem] {
        let rows = try await client.call("d.multicall2", ["", "main"] + RTorrentClient.fields.map { .string($0) }).arrayValue ?? []
        return rows.compactMap { $0.arrayValue }.map(Self.item)
    }

    public func transferInfo() async throws -> DLTransferInfo {
        let r = try await client.multicall([
            ("throttle.global_down.rate", []), ("throttle.global_up.rate", []),
            ("throttle.global_down.max_rate", []), ("throttle.global_up.max_rate", []), ("system.client_version", [])
        ])
        func limit(_ v: XMLRPCValue?) -> Int? { (v?.intValue ?? 0) > 0 ? v?.intValue : nil }
        return DLTransferInfo(downloadSpeed: r[safe: 0]?.intValue ?? 0, uploadSpeed: r[safe: 1]?.intValue ?? 0,
                              downloadLimit: limit(r[safe: 2]), uploadLimit: limit(r[safe: 3]), version: r[safe: 4]?.stringValue)
    }

    /// rTorrent has no label list; the labels in use are the categories.
    public func categories() async throws -> [String] {
        let rows = try await client.call("d.multicall2", ["", "main", "d.custom1="]).arrayValue ?? []
        return Set(rows.compactMap { $0[0]?.stringValue.flatMap(Self.decodeLabel) }).sorted()
    }

    // MARK: Actions

    private func each(_ ids: [String], _ methods: [String], _ extra: [XMLRPCValue] = []) async throws {
        try await client.multicall(ids.flatMap { id in methods.map { ($0, [XMLRPCValue.string(id)] + extra) } })
    }

    /// Pausing stops the torrent (closes its files), as ruTorrent's "Stop" does.
    public func pause(_ ids: [String]) async throws { try await each(ids, ["d.stop"]) }
    public func resume(_ ids: [String]) async throws { try await each(ids, ["d.resume", "d.start"]) }

    public func pauseAll() async throws { try await pause(try await allHashes()) }
    public func resumeAll() async throws { try await resume(try await allHashes()) }

    private func allHashes() async throws -> [String] {
        (try await client.call("d.multicall2", ["", "main", "d.hash="]).arrayValue ?? []).compactMap { $0[0]?.stringValue }
    }

    /// rTorrent can't delete data itself. With `deleteData`, the content (`<d.directory>` for a
    /// multi-file torrent, `<d.directory>/<d.name>` for a single file) is removed with
    /// `execute.throw rm -rf -- <path>` after erasing, but only when that path is absolute, at least
    /// two levels deep, free of `..`, and neither the default download directory nor its parent.
    public func delete(_ ids: [String], deleteData: Bool) async throws {
        guard deleteData else { try await each(ids, ["d.erase"]); return }
        let defaultDir = try await client.call("directory.default").stringValue ?? ""
        for id in ids {
            let r = try await client.multicall([("d.directory", [.string(id)]), ("d.name", [.string(id)]),
                                                ("d.is_multi_file", [.string(id)])])
            let dir = r[safe: 0]?.stringValue ?? "", name = r[safe: 1]?.stringValue ?? ""
            let path = r[safe: 2]?.intValue == 1 ? dir : dir + "/" + name
            try await client.multicall([("d.stop", [.string(id)]), ("d.close", [.string(id)]), ("d.erase", [.string(id)])])
            guard !name.isEmpty, !name.contains("/"), Self.isSafeToDelete(path, name: name, defaultDirectory: defaultDir) else { continue }
            try await client.call("execute.throw", ["", "rm", "-rf", "--", .string(path)])
        }
    }

    /// The path must end with the torrent's own name, so a multi-file torrent whose directory was pointed at a
    /// shared folder (e.g. `/data/movies`) never deletes that folder.
    static func isSafeToDelete(_ path: String, name: String, defaultDirectory: String) -> Bool {
        func norm(_ p: String) -> String {
            var s = p
            while s.count > 1, s.hasSuffix("/") { s.removeLast() }
            return s
        }
        let p = norm(path)
        let parts = p.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard p.hasPrefix("/"), parts.count >= 2, !parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) else { return false }
        let d = norm(defaultDirectory)
        let parent = d.lastIndex(of: "/").map { String(d[..<$0]) } ?? ""
        guard parts.last.map(String.init) == name else { return false }
        // Never the default directory, nor any of its ancestors.
        if !d.isEmpty, d == p || d.hasPrefix(p + "/") { return false }
        let protected = [d, parent].filter { !$0.isEmpty }
        return !protected.contains(p)
    }

    private func loadCommands(_ o: DLAddOptions) -> [XMLRPCValue] {
        var cmds: [XMLRPCValue] = []
        if let c = o.category, !c.isEmpty { cmds.append(.string("d.custom1.set=\(Self.encodeLabel(c))")) }
        if let p = o.savePath, !p.isEmpty { cmds.append(.string("d.directory.set=\"\(p.replacingOccurrences(of: "\"", with: ""))\"")) }
        if let p = o.priority { cmds.append(.string("d.priority.set=\(Self.rtPriority(p))")) }
        return cmds
    }

    public func add(url: String, options: DLAddOptions) async throws {
        try await client.call(options.paused ? "load.normal" : "load.start", ["", .string(url)] + loadCommands(options))
    }

    public func add(file: Data, filename: String, options: DLAddOptions) async throws {
        try await client.call(options.paused ? "load.raw" : "load.raw_start", ["", .base64(file)] + loadCommands(options))
    }

    public func setCategory(_ ids: [String], category: String?) async throws {
        try await each(ids, ["d.custom1.set"], [.string(Self.encodeLabel(category ?? ""))])
    }

    public func setPriority(_ ids: [String], priority: Int) async throws {
        try await each(ids, ["d.priority.set"], [.int(Int64(Self.rtPriority(priority)))])
    }

    public func setGlobalLimits(download: Int?, upload: Int?) async throws {
        try await client.multicall([
            ("throttle.global_down.max_rate.set", ["", .int(Int64(max(0, download ?? 0)))]),
            ("throttle.global_up.max_rate.set", ["", .int(Int64(max(0, upload ?? 0)))])
        ])
    }

    public func recheck(_ ids: [String]) async throws { try await each(ids, ["d.check_hash"]) }
    public func reannounce(_ ids: [String]) async throws { try await each(ids, ["d.tracker_announce"]) }

    // MARK: Files

    /// f.priority: 0 off, 1 normal, 2 high.
    public func files(_ id: String) async throws -> [DLFile] {
        let rows = try await client.call("f.multicall", [.string(id), "", "f.path=", "f.size_bytes=", "f.completed_chunks=",
                                                         "f.size_chunks=", "f.priority="]).arrayValue ?? []
        return rows.enumerated().map { i, r in
            let chunks = r[3]?.int64Value ?? 0
            let p = r[4]?.intValue ?? 1
            return DLFile(id: i, path: r[0]?.stringValue ?? "", size: r[1]?.int64Value ?? 0,
                          progress: chunks > 0 ? Double(r[2]?.int64Value ?? 0) / Double(chunks) : 0,
                          priority: p == 0 ? -1 : p >= 2 ? 1 : 0)
        }
    }

    public func setFilePriority(_ id: String, files: [Int], priority: Int) async throws {
        let p: Int64 = priority < 0 ? 0 : priority == 0 ? 1 : 2
        var calls: [(String, [XMLRPCValue])] = files.map { ("f.priority.set", [.string("\(id):f\($0)"), .int(p)]) }
        calls.append(("d.update_priorities", [.string(id)]))
        try await client.multicall(calls)
    }
}
