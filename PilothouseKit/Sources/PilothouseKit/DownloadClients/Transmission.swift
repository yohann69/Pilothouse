import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization

/// Transmission RPC (`/transmission/rpc`): JSON requests, optional HTTP Basic auth, and the
/// `X-Transmission-Session-Id` CSRF handshake (HTTP 409 carries the id to resend with).
public final class TransmissionClient: Sendable {
    public let http: HTTPClient
    let rpcPath: String
    private let sessionID = Mutex<String?>(nil)

    public init(config: ServiceConfig) {
        let (c, path) = DownloadClientSupport.splitEndpoint(config, defaultPath: "/transmission/rpc",
                                                            suffixes: ["/transmission/rpc", "/rpc"])
        http = HTTPClient(config: c, authHeaders: DownloadClientSupport.basicAuth(config))
        rpcPath = path == "/rpc" ? "/rpc" : "/transmission/rpc"
    }

    /// Calls `method` and returns its `arguments`.
    @discardableResult
    public func call(_ method: String, _ arguments: [String: JSONValue] = [:]) async throws -> JSONValue {
        let body = try JSONCoding.encoder.encode(JSONValue.object(["method": .string(method), "arguments": .object(arguments)]))
        for _ in 0..<3 {
            var headers: [String: String] = [:]
            if let id = sessionID.withLock({ $0 }) { headers["X-Transmission-Session-Id"] = id }
            let (data, resp) = try await http.send(.post, rpcPath, body: .json(body), headers: headers,
                                                   acceptStatus: { (200..<300).contains($0) || $0 == 409 })
            if resp.statusCode == 409 {
                guard let id = resp.value(forHTTPHeaderField: "X-Transmission-Session-Id") else {
                    throw APIError.http(status: 409, message: "Missing X-Transmission-Session-Id")
                }
                sessionID.withLock { $0 = id }
                continue
            }
            let json = try HTTPClient.decode(JSONValue.self, from: data, path: rpcPath)
            let result = json["result"]?.stringValue ?? ""
            guard result == "success" else { throw APIError.http(status: resp.statusCode, message: result.isEmpty ? "RPC error" : result) }
            return json["arguments"] ?? .object([:])
        }
        throw APIError.http(status: 409, message: "Transmission session handshake failed")
    }

    public static let torrentFields: [String] = [
        "id", "hashString", "name", "status", "error", "errorString", "percentDone", "sizeWhenDone", "totalSize",
        "leftUntilDone", "downloadedEver", "uploadedEver", "rateDownload", "rateUpload", "eta", "uploadRatio",
        "peersSendingToUs", "peersGettingFromUs", "peersConnected", "labels", "downloadDir", "addedDate", "doneDate",
        "queuePosition", "bandwidthPriority", "isFinished", "isStalled", "trackers", "recheckProgress", "metadataPercentComplete"
    ]

    public func torrents(ids: [String]? = nil, fields: [String] = TransmissionClient.torrentFields) async throws -> [JSONValue] {
        var args: [String: JSONValue] = ["fields": .array(fields.map { .string($0) })]
        if let ids { args["ids"] = Self.ids(ids) }
        return try await call("torrent-get", args)["torrents"]?.arrayValue ?? []
    }

    public func session() async throws -> JSONValue { try await call("session-get") }

    /// Torrent ids: numeric ids stay numbers, info-hashes stay strings (Transmission accepts both).
    static func ids(_ ids: [String]) -> JSONValue {
        .array(ids.map { id in Int(id).map { .number(Double($0)) } ?? .string(id) })
    }
}

/// Transmission behind the download-client family contract. Items are keyed by info-hash.
/// Transmission has labels but no categories, so labels map to `tags` and `category` stays nil.
public struct TransmissionDownloadProvider: DownloadClientProvider {
    public let client: TransmissionClient
    public var kind: ServiceKind { .transmission }
    public var capabilities: DLCapabilities {
        [.pauseResume, .pauseAll, .deleteWithData, .recheck, .reannounce, .tags, .queueOrder, .priority, .perItemLimits,
         .globalLimits, .alternativeSpeeds, .files, .filePriority, .move, .rename, .addURL, .addFile, .trackers]
    }

    public init(client: TransmissionClient) { self.client = client }
    public init(config: ServiceConfig) { client = TransmissionClient(config: config) }

    // MARK: Mapping

    /// Transmission `status`: 0 stopped, 1 check wait, 2 checking, 3 download wait, 4 downloading, 5 seed wait, 6 seeding.
    public static func state(status: Int, error: Int, percentDone: Double, isFinished: Bool = false, isStalled: Bool = false) -> DLState {
        if error == 3 { return .error }          // local error (disk, missing files)
        switch status {
        case 0: return percentDone >= 1 || isFinished ? .completed : .paused
        case 1, 2: return .checking
        case 3, 5: return .queued
        case 4: return isStalled ? .stalled : .downloading
        case 6: return .seeding
        default: return .unknown
        }
    }

    static func rawState(_ status: Int) -> String {
        ["stopped", "check pending", "checking", "download pending", "downloading", "seed pending", "seeding"][safe: status] ?? "unknown"
    }

    public static func item(_ t: JSONValue) -> DLItem {
        let status = t["status"]?.intValue ?? -1
        let error = t["error"]?.intValue ?? 0
        let percent = t["percentDone"]?.doubleValue ?? 0
        let eta = t["eta"]?.doubleValue ?? -1
        let ratio = t["uploadRatio"]?.doubleValue ?? -1
        let hash = t["hashString"]?.stringValue ?? t["id"]?.stringValue ?? ""
        let tracker = t["trackers"]?.arrayValue?.first?["announce"]?.stringValue
        let errorString = t["errorString"]?.stringValue ?? ""
        return DLItem(
            id: hash, name: t["name"]?.stringValue ?? "", protocol: .torrent,
            state: state(status: status, error: error, percentDone: percent, isFinished: t["isFinished"]?.boolValue ?? false,
                         isStalled: t["isStalled"]?.boolValue ?? false),
            rawState: error == 0 ? rawState(status) : rawState(status) + " (error)",
            progress: status == 2 ? (t["recheckProgress"]?.doubleValue ?? percent) : percent,
            size: t["sizeWhenDone"]?.int64Value ?? t["totalSize"]?.int64Value ?? 0,
            downloaded: t["downloadedEver"]?.int64Value ?? 0, uploaded: t["uploadedEver"]?.int64Value ?? 0,
            downloadSpeed: t["rateDownload"]?.intValue ?? 0, uploadSpeed: t["rateUpload"]?.intValue ?? 0,
            eta: eta >= 0 ? eta : nil, ratio: ratio >= 0 ? ratio : nil,
            seeds: t["peersSendingToUs"]?.intValue, peers: t["peersConnected"]?.intValue,
            category: nil, tags: t["labels"]?.arrayValue?.compactMap(\.stringValue) ?? [],
            savePath: t["downloadDir"]?.stringValue, addedAt: DownloadClientSupport.date(t["addedDate"]?.doubleValue),
            completedAt: DownloadClientSupport.date(t["doneDate"]?.doubleValue),
            queuePosition: t["queuePosition"]?.intValue.map { $0 + 1 },
            priority: t["bandwidthPriority"]?.intValue,
            errorMessage: error != 0 && !errorString.isEmpty ? errorString : nil,
            tracker: tracker, infoHash: hash.isEmpty ? nil : hash.uppercased())
    }

    // MARK: Reading

    public func items() async throws -> [DLItem] { try await client.torrents().map(Self.item) }

    public func transferInfo() async throws -> DLTransferInfo {
        async let statsCall = client.call("session-stats")
        async let sessionCall = client.session()
        let (stats, session) = try await (statsCall, sessionCall)
        let unit = Self.speedBytes(session)
        func limit(_ key: String) -> Int? {
            session[key + "-enabled"]?.boolValue == true ? (session[key]?.intValue ?? 0) * unit : nil
        }
        var free: Int64?
        if let dir = session["download-dir"]?.stringValue {
            free = try? await client.call("free-space", ["path": .string(dir)])["size-bytes"]?.int64Value
        }
        return DLTransferInfo(downloadSpeed: stats["downloadSpeed"]?.intValue ?? 0, uploadSpeed: stats["uploadSpeed"]?.intValue ?? 0,
                              downloadLimit: limit("speed-limit-down"), uploadLimit: limit("speed-limit-up"),
                              alternativeSpeedsEnabled: session["alt-speed-enabled"]?.boolValue,
                              freeSpace: free, version: session["version"]?.stringValue)
    }

    /// Bytes per speed unit (`units.speed-bytes`, 1000 by default).
    static func speedBytes(_ session: JSONValue) -> Int { session["units"]?["speed-bytes"]?.intValue ?? 1000 }

    public func categories() async throws -> [String] { [] }

    // MARK: Actions

    private func ids(_ ids: [String]) -> [String: JSONValue] { ["ids": TransmissionClient.ids(ids)] }

    public func pause(_ ids: [String]) async throws { try await client.call("torrent-stop", self.ids(ids)) }
    public func resume(_ ids: [String]) async throws { try await client.call("torrent-start", self.ids(ids)) }
    public func delete(_ ids: [String], deleteData: Bool) async throws {
        var args = self.ids(ids)
        args["delete-local-data"] = .bool(deleteData)
        try await client.call("torrent-remove", args)
    }
    // No `ids` = every torrent.
    public func pauseAll() async throws { try await client.call("torrent-stop") }
    public func resumeAll() async throws { try await client.call("torrent-start") }

    private func addArguments(_ o: DLAddOptions) -> [String: JSONValue] {
        var args: [String: JSONValue] = ["paused": .bool(o.paused)]
        if let p = o.savePath, !p.isEmpty { args["download-dir"] = .string(p) }
        let labels = o.tags + (o.category.map { [$0] } ?? [])
        if !labels.isEmpty { args["labels"] = .array(labels.map { .string($0) }) }
        if let p = o.priority { args["bandwidthPriority"] = .number(Double(max(-1, min(1, p)))) }
        return args
    }

    public func add(url: String, options: DLAddOptions) async throws {
        var args = addArguments(options)
        args["filename"] = .string(url)
        try await client.call("torrent-add", args)
    }

    public func add(file: Data, filename: String, options: DLAddOptions) async throws {
        var args = addArguments(options)
        args["metainfo"] = .string(file.base64EncodedString())
        try await client.call("torrent-add", args)
    }

    public func setTags(_ ids: [String], add: [String], remove: [String]) async throws {
        let current = try await client.torrents(ids: ids, fields: ["id", "hashString", "labels"])
        for t in current {
            var labels = t["labels"]?.arrayValue?.compactMap(\.stringValue) ?? []
            labels.removeAll { remove.contains($0) }
            for l in add where !labels.contains(l) { labels.append(l) }
            guard let id = t["id"]?.intValue else { continue }
            try await client.call("torrent-set", ["ids": .array([.number(Double(id))]), "labels": .array(labels.map { .string($0) })])
        }
    }

    /// Bandwidth priority: -1 low, 0 normal, 1 high.
    public func setPriority(_ ids: [String], priority: Int) async throws {
        var args = self.ids(ids)
        args["bandwidthPriority"] = .number(Double(max(-1, min(1, priority))))
        try await client.call("torrent-set", args)
    }

    public func moveInQueue(_ ids: [String], toTop: Bool) async throws {
        try await client.call(toTop ? "queue-move-top" : "queue-move-bottom", self.ids(ids))
    }

    public func setLimits(_ ids: [String], download: Int?, upload: Int?) async throws {
        let unit = Self.speedBytes(try await client.session())
        var args = self.ids(ids)
        args["downloadLimited"] = .bool(download != nil && download! > 0)
        args["uploadLimited"] = .bool(upload != nil && upload! > 0)
        if let d = download, d > 0 { args["downloadLimit"] = .number(Double(max(1, d / unit))) }
        if let u = upload, u > 0 { args["uploadLimit"] = .number(Double(max(1, u / unit))) }
        try await client.call("torrent-set", args)
    }

    public func setGlobalLimits(download: Int?, upload: Int?) async throws {
        let unit = Self.speedBytes(try await client.session())
        var args: [String: JSONValue] = [
            "speed-limit-down-enabled": .bool(download != nil && download! > 0),
            "speed-limit-up-enabled": .bool(upload != nil && upload! > 0)
        ]
        if let d = download, d > 0 { args["speed-limit-down"] = .number(Double(max(1, d / unit))) }
        if let u = upload, u > 0 { args["speed-limit-up"] = .number(Double(max(1, u / unit))) }
        try await client.call("session-set", args)
    }

    public func setAlternativeSpeeds(_ on: Bool) async throws {
        try await client.call("session-set", ["alt-speed-enabled": .bool(on)])
    }

    public func recheck(_ ids: [String]) async throws { try await client.call("torrent-verify", self.ids(ids)) }
    public func reannounce(_ ids: [String]) async throws { try await client.call("torrent-reannounce", self.ids(ids)) }

    public func move(_ ids: [String], to path: String) async throws {
        var args = self.ids(ids)
        args["location"] = .string(path)
        args["move"] = .bool(true)
        try await client.call("torrent-set-location", args)
    }

    /// Renames the torrent's top-level file or folder.
    public func rename(_ id: String, to name: String) async throws {
        guard let current = try await client.torrents(ids: [id], fields: ["id", "name"]).first?["name"]?.stringValue else {
            throw APIError.http(status: 404, message: "Torrent not found")
        }
        var args = ids([id])
        args["path"] = .string(current)
        args["name"] = .string(name)
        try await client.call("torrent-rename-path", args)
    }

    // MARK: Files

    public func files(_ id: String) async throws -> [DLFile] {
        guard let t = try await client.torrents(ids: [id], fields: ["id", "files", "fileStats"]).first else { return [] }
        return Self.files(t)
    }

    static func files(_ t: JSONValue) -> [DLFile] {
        let files = t["files"]?.arrayValue ?? []
        let stats = t["fileStats"]?.arrayValue ?? []
        return files.enumerated().map { i, f in
            let st = stats[safe: i]
            let length = f["length"]?.int64Value ?? 0
            let done = f["bytesCompleted"]?.int64Value ?? 0
            let wanted = st?["wanted"]?.boolValue ?? true
            let prio = st?["priority"]?.intValue ?? 0
            return DLFile(id: i, path: f["name"]?.stringValue ?? "", size: length,
                          progress: length > 0 ? Double(done) / Double(length) : 1,
                          priority: !wanted ? -1 : prio > 0 ? 1 : 0)
        }
    }

    /// -1 skips the files; 0 normal; 1 or more high (Transmission has no "maximum").
    public func setFilePriority(_ id: String, files: [Int], priority: Int) async throws {
        var args = ids([id])
        let list = JSONValue(files)
        if priority < 0 {
            args["files-unwanted"] = list
        } else {
            args["files-wanted"] = list
            args[priority > 0 ? "priority-high" : "priority-normal"] = list
        }
        try await client.call("torrent-set", args)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
