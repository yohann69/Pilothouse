import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization

/// Deluge Web UI JSON-RPC (`/json`). Signs in with the web password (`auth.login`), keeps the
/// `_session_id` cookie itself (so it also works where the URL session drops cookies), and
/// connects the web UI to its daemon when it isn't connected yet.
public final class DelugeClient: Sendable {
    public let http: HTTPClient
    let password: String
    let jsonPath: String
    private let session = Mutex<String?>(nil)
    private let nextID = Atomic<Int>(1)

    public init(config: ServiceConfig) {
        let (c, path) = DownloadClientSupport.splitEndpoint(config, defaultPath: "/json", suffixes: ["/json"])
        http = HTTPClient(config: c)
        password = config.password
        jsonPath = path
    }

    public struct RPCError: Error, LocalizedError, Sendable {
        public var code: Int
        public var message: String
        public var errorDescription: String? { "Deluge: \(message)" }
    }

    private func raw(_ method: String, _ params: [JSONValue]) async throws -> (JSONValue, HTTPURLResponse) {
        let id = nextID.add(1, ordering: .relaxed).newValue
        let body = try JSONCoding.encoder.encode(JSONValue.object(["method": .string(method), "params": .array(params), "id": .number(Double(id))]))
        var headers: [String: String] = [:]
        if let s = session.withLock({ $0 }) { headers["Cookie"] = "_session_id=\(s)" }
        let (data, resp) = try await http.send(.post, jsonPath, body: .json(body), headers: headers)
        if let s = DownloadClientSupport.cookie("_session_id", in: resp) { session.withLock { $0 = s } }
        let json = try HTTPClient.decode(JSONValue.self, from: data, path: jsonPath)
        if let err = json["error"], !err.isNull {
            throw RPCError(code: err["code"]?.intValue ?? 0, message: err["message"]?.stringValue ?? "RPC error")
        }
        return (json["result"] ?? .null, resp)
    }

    public func login() async throws {
        let (ok, _) = try await raw("auth.login", [.string(password)])
        guard ok.boolValue == true else { throw APIError.loginFailed("Wrong Deluge web password") }
        try await ensureConnected()
    }

    /// Connects the web UI to the first known daemon when it isn't connected.
    func ensureConnected() async throws {
        if try await raw("web.connected", []).0.boolValue == true { return }
        let hosts = try await raw("web.get_hosts", []).0.arrayValue ?? []
        guard let host = hosts.first?[0]?.stringValue else { throw APIError.network("Deluge web UI has no daemon configured") }
        _ = try await raw("web.connect", [.string(host)])
        for _ in 0..<20 {
            if try await raw("web.connected", []).0.boolValue == true { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw APIError.network("Deluge web UI couldn't connect to its daemon")
    }

    /// Calls `method`, signing in (and connecting to the daemon) once when needed.
    @discardableResult
    public func call(_ method: String, _ params: [JSONValue] = []) async throws -> JSONValue {
        do {
            return try await raw(method, params).0
        } catch let e as RPCError where e.code == 1 || e.code == 2 {
            // 1: not authenticated; 2: unknown method (core.* while the web UI isn't connected to a daemon).
            try await login()
            return try await raw(method, params).0
        }
    }

    public static let torrentKeys: [String] = [
        "hash", "name", "state", "progress", "total_wanted", "total_size", "all_time_download", "total_uploaded",
        "download_payload_rate", "upload_payload_rate", "eta", "ratio", "num_seeds", "num_peers", "label",
        "download_location", "save_path", "time_added", "completed_time", "queue", "tracker_host", "tracker",
        "message", "is_finished", "paused", "max_download_speed", "max_upload_speed"
    ]
}

/// Deluge behind the download-client family contract. Categories come from the Label plugin;
/// when it's disabled, labels are simply absent.
public struct DelugeDownloadProvider: DownloadClientProvider {
    public let client: DelugeClient
    public var kind: ServiceKind { .deluge }
    public var capabilities: DLCapabilities {
        [.pauseResume, .pauseAll, .deleteWithData, .recheck, .reannounce, .categories, .queueOrder, .perItemLimits,
         .globalLimits, .files, .filePriority, .move, .rename, .addURL, .addFile, .trackers]
    }

    public init(client: DelugeClient) { self.client = client }
    public init(config: ServiceConfig) { client = DelugeClient(config: config) }

    // MARK: Mapping

    public static func state(_ s: String, progress: Double) -> DLState {
        switch s {
        case "Downloading": .downloading
        case "Seeding": .seeding
        case "Paused": progress >= 100 ? .completed : .paused
        case "Checking", "Allocating": .checking
        case "Queued": .queued
        case "Moving": .moving
        case "Error": .error
        default: .unknown
        }
    }

    public static func item(hash: String, _ t: JSONValue) -> DLItem {
        let state = t["state"]?.stringValue ?? ""
        let progress = t["progress"]?.doubleValue ?? 0
        let eta = t["eta"]?.doubleValue ?? 0
        let ratio = t["ratio"]?.doubleValue ?? -1
        let queue = t["queue"]?.intValue ?? -1
        let message = t["message"]?.stringValue ?? ""
        let label = t["label"]?.stringValue ?? ""
        return DLItem(
            id: hash, name: t["name"]?.stringValue ?? "", protocol: .torrent, state: Self.state(state, progress: progress),
            rawState: state, progress: progress / 100,
            size: t["total_wanted"]?.int64Value ?? t["total_size"]?.int64Value ?? 0,
            downloaded: t["all_time_download"]?.int64Value ?? 0, uploaded: t["total_uploaded"]?.int64Value ?? 0,
            downloadSpeed: t["download_payload_rate"]?.intValue ?? 0, uploadSpeed: t["upload_payload_rate"]?.intValue ?? 0,
            eta: eta > 0 ? eta : nil, ratio: ratio >= 0 ? ratio : nil,
            seeds: t["num_seeds"]?.intValue, peers: t["num_peers"]?.intValue,
            category: label.isEmpty ? nil : label,
            savePath: DownloadClientSupport.nonEmpty(t["download_location"]?.stringValue) ?? t["save_path"]?.stringValue,
            addedAt: DownloadClientSupport.date(t["time_added"]?.doubleValue),
            completedAt: DownloadClientSupport.date(t["completed_time"]?.doubleValue),
            queuePosition: queue >= 0 ? queue + 1 : nil,
            errorMessage: state == "Error" && message != "OK" ? DownloadClientSupport.nonEmpty(message) : nil,
            tracker: DownloadClientSupport.nonEmpty(t["tracker"]?.stringValue) ?? DownloadClientSupport.nonEmpty(t["tracker_host"]?.stringValue),
            infoHash: hash.uppercased())
    }

    // MARK: Reading

    private func status(_ ids: [String]?, keys: [String]) async throws -> [String: JSONValue] {
        let filter: JSONValue = ids.map { ["id": .array($0.map { .string($0) })] } ?? .object([:])
        return try await client.call("core.get_torrents_status", [filter, .array(keys.map { .string($0) })]).objectValue ?? [:]
    }

    public func items() async throws -> [DLItem] {
        try await status(nil, keys: DelugeClient.torrentKeys).map { Self.item(hash: $0.key, $0.value) }
            .sorted { ($0.addedAt ?? .distantPast, $0.id) < ($1.addedAt ?? .distantPast, $1.id) }
    }

    public func transferInfo() async throws -> DLTransferInfo {
        let s = try await client.call("core.get_session_status", [["payload_download_rate", "payload_upload_rate"]])
        let cfg = try await client.call("core.get_config_values", [["max_download_speed", "max_upload_speed", "download_location"]])
        // KiB/s; -1 (or 0 in some versions' UI) means unlimited.
        func limit(_ k: String) -> Int? {
            let v = cfg[k]?.doubleValue ?? -1
            return v > 0 ? Int(v * 1024) : nil
        }
        var free: Int64?
        if let dir = cfg["download_location"]?.stringValue {
            free = try? await client.call("core.get_free_space", [.string(dir)]).int64Value
        }
        let version = try? await client.call("daemon.get_version").stringValue
        return DLTransferInfo(downloadSpeed: s["payload_download_rate"]?.intValue ?? 0, uploadSpeed: s["payload_upload_rate"]?.intValue ?? 0,
                              downloadLimit: limit("max_download_speed"), uploadLimit: limit("max_upload_speed"),
                              freeSpace: free.flatMap { $0 >= 0 ? $0 : nil }, version: version)
    }

    /// Whether the Label plugin is enabled on the daemon.
    public func labelPluginEnabled() async throws -> Bool {
        let plugins = try await client.call("core.get_enabled_plugins").arrayValue?.compactMap(\.stringValue) ?? []
        return plugins.contains("Label")
    }

    public func categories() async throws -> [String] {
        guard try await labelPluginEnabled() else { return [] }
        return (try await client.call("label.get_labels").arrayValue?.compactMap(\.stringValue) ?? []).sorted()
    }

    // MARK: Actions

    private func idList(_ ids: [String]) -> JSONValue { .array(ids.map { .string($0) }) }

    public func pause(_ ids: [String]) async throws { try await client.call("core.pause_torrents", [idList(ids)]) }
    public func resume(_ ids: [String]) async throws { try await client.call("core.resume_torrents", [idList(ids)]) }

    public func delete(_ ids: [String], deleteData: Bool) async throws {
        for id in ids { try await client.call("core.remove_torrent", [.string(id), .bool(deleteData)]) }
    }

    private func allIDs() async throws -> [String] {
        try await client.call("core.get_session_state").arrayValue?.compactMap(\.stringValue) ?? []
    }
    public func pauseAll() async throws { try await pause(try await allIDs()) }
    public func resumeAll() async throws { try await resume(try await allIDs()) }

    private func addOptions(_ o: DLAddOptions) -> JSONValue {
        var opts: [String: JSONValue] = ["add_paused": .bool(o.paused)]
        if let p = o.savePath, !p.isEmpty { opts["download_location"] = .string(p) }
        return .object(opts)
    }

    public func add(url: String, options: DLAddOptions) async throws {
        let method = url.lowercased().hasPrefix("magnet:") ? "core.add_torrent_magnet" : "core.add_torrent_url"
        let hash = try await client.call(method, [.string(url), addOptions(options)]).stringValue
        try await afterAdd(hash, options)
    }

    public func add(file: Data, filename: String, options: DLAddOptions) async throws {
        let hash = try await client.call("core.add_torrent_file", [.string(filename), .string(file.base64EncodedString()), addOptions(options)]).stringValue
        try await afterAdd(hash, options)
    }

    private func afterAdd(_ hash: String?, _ options: DLAddOptions) async throws {
        guard let hash, !hash.isEmpty else { return }
        if let c = options.category, !c.isEmpty, try await labelPluginEnabled() { try await setCategory([hash], category: c) }
    }

    /// Label plugin labels are lowercase; a missing label is created first.
    public func setCategory(_ ids: [String], category: String?) async throws {
        guard try await labelPluginEnabled() else { throw DLError.unsupported("Labels (enable Deluge's Label plugin)") }
        let label = (category ?? "").lowercased()
        if !label.isEmpty {
            let existing = try await client.call("label.get_labels").arrayValue?.compactMap(\.stringValue) ?? []
            if !existing.contains(label) { try await client.call("label.add", [.string(label)]) }
        }
        for id in ids { try await client.call("label.set_torrent", [.string(id), .string(label)]) }
    }

    public func moveInQueue(_ ids: [String], toTop: Bool) async throws {
        try await client.call(toTop ? "core.queue_top" : "core.queue_bottom", [idList(ids)])
    }

    /// Deluge limits are KiB/s; -1 is unlimited.
    static func kib(_ bytes: Int?) -> JSONValue {
        guard let bytes, bytes > 0 else { return -1 }
        return .number(Double(max(1, bytes / 1024)))
    }

    public func setLimits(_ ids: [String], download: Int?, upload: Int?) async throws {
        try await client.call("core.set_torrent_options", [idList(ids), ["max_download_speed": Self.kib(download), "max_upload_speed": Self.kib(upload)]])
    }

    public func setGlobalLimits(download: Int?, upload: Int?) async throws {
        try await client.call("core.set_config", [["max_download_speed": Self.kib(download), "max_upload_speed": Self.kib(upload)]])
    }

    public func recheck(_ ids: [String]) async throws { try await client.call("core.force_recheck", [idList(ids)]) }
    public func reannounce(_ ids: [String]) async throws { try await client.call("core.force_reannounce", [idList(ids)]) }
    public func move(_ ids: [String], to path: String) async throws { try await client.call("core.move_storage", [idList(ids), .string(path)]) }

    /// Renames the torrent's content: the top folder of a multi-file torrent, or the file of a single-file one.
    public func rename(_ id: String, to name: String) async throws {
        let st = try await client.call("core.get_torrent_status", [.string(id), ["name", "files"]])
        let files = st["files"]?.arrayValue ?? []
        let current = st["name"]?.stringValue ?? ""
        if files.count == 1, let path = files[0]["path"]?.stringValue, !path.contains("/") {
            try await client.call("core.rename_files", [.string(id), [[0, .string(name)]]])
        } else {
            try await client.call("core.rename_folder", [.string(id), .string(current + "/"), .string(name + "/")])
        }
    }

    // MARK: Files

    /// Deluge file priorities: 0 skip, 1 low, 4 normal, 7 high (libtorrent 0…7).
    static func filePriority(_ p: Int) -> Int {
        switch p { case 0: -1; case 1...4: 0; case 5...6: 1; default: 2 }
    }
    static func delugePriority(_ p: Int) -> Int {
        switch p { case ..<0: 0; case 0: 4; case 1: 6; default: 7 }
    }

    public func files(_ id: String) async throws -> [DLFile] {
        let st = try await client.call("core.get_torrent_status", [.string(id), ["files", "file_progress", "file_priorities"]])
        let files = st["files"]?.arrayValue ?? []
        let progress = st["file_progress"]?.arrayValue ?? []
        let prios = st["file_priorities"]?.arrayValue ?? []
        return files.enumerated().map { i, f in
            let index = f["index"]?.intValue ?? i
            return DLFile(id: index, path: f["path"]?.stringValue ?? "", size: f["size"]?.int64Value ?? 0,
                          progress: progress[safe: index]?.doubleValue ?? 0,
                          priority: Self.filePriority(prios[safe: index]?.intValue ?? 4))
        }
    }

    public func setFilePriority(_ id: String, files: [Int], priority: Int) async throws {
        let st = try await client.call("core.get_torrent_status", [.string(id), ["file_priorities"]])
        var prios = st["file_priorities"]?.arrayValue?.map { $0.intValue ?? 4 } ?? []
        for f in files where prios.indices.contains(f) { prios[f] = Self.delugePriority(priority) }
        try await client.call("core.set_torrent_options", [[.string(id)], ["file_priorities": JSONValue(prios)]])
    }
}
