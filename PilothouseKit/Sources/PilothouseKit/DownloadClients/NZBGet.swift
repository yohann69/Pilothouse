import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// NZBGet JSON-RPC (`/jsonrpc`) with HTTP Basic auth (ControlUsername / ControlPassword).
public final class NZBGetClient: Sendable {
    public let http: HTTPClient
    let rpcPath: String

    public init(config: ServiceConfig) {
        let (c, path) = DownloadClientSupport.splitEndpoint(config, defaultPath: "/jsonrpc", suffixes: ["/jsonrpc"])
        http = HTTPClient(config: c, authHeaders: DownloadClientSupport.basicAuth(config))
        rpcPath = path
    }

    @discardableResult
    public func call(_ method: String, _ params: [JSONValue] = []) async throws -> JSONValue {
        let body = try JSONCoding.encoder.encode(JSONValue.object(["method": .string(method), "params": .array(params), "id": 1]))
        let (data, _) = try await http.send(.post, rpcPath, body: .json(body))
        let json = try HTTPClient.decode(JSONValue.self, from: data, path: rpcPath)
        if let err = json["error"], !err.isNull {
            throw APIError.http(status: 200, message: err["message"]?.stringValue ?? err.stringValue ?? "RPC error")
        }
        return json["result"] ?? .null
    }

    /// `editqueue(Command, Param, IDs)` (NZBGet ≥ 18); throws when NZBGet reports failure.
    public func editQueue(_ command: String, _ param: String = "", ids: [Int]) async throws {
        let ok = try await call("editqueue", [.string(command), .string(param), JSONValue(ids)])
        if ok.boolValue == false { throw APIError.http(status: 200, message: "NZBGet rejected \(command)") }
    }
}

/// NZBGet behind the download-client family contract. Items are keyed by NZBID.
public struct NZBGetDownloadProvider: DownloadClientProvider {
    public let client: NZBGetClient
    public var kind: ServiceKind { .nzbget }
    public var capabilities: DLCapabilities {
        [.pauseResume, .pauseAll, .deleteWithData, .categories, .queueOrder, .priority, .globalLimits, .files,
         .addURL, .addFile, .history, .retry]
    }

    public init(client: NZBGetClient) { self.client = client }
    public init(config: ServiceConfig) { client = NZBGetClient(config: config) }

    // MARK: Mapping

    public static func queueState(_ s: String) -> DLState {
        switch s {
        case "QUEUED", "FETCHING": .queued
        case "PAUSED": .paused
        case "DOWNLOADING": .downloading
        case "PP_QUEUED", "LOADING_PARS", "VERIFYING_SOURCES", "REPAIRING", "VERIFYING_REPAIRED", "RENAMING",
             "UNPACKING", "MOVING", "EXECUTING_SCRIPT", "PP_FINISHED": .postProcessing
        default: .unknown
        }
    }

    public static func stageName(_ s: String) -> String? {
        switch s {
        case "PP_QUEUED": "Waiting for post-processing"
        case "LOADING_PARS": "Loading pars"
        case "VERIFYING_SOURCES": "Verifying"
        case "REPAIRING": "Repairing"
        case "VERIFYING_REPAIRED": "Verifying repaired files"
        case "RENAMING": "Renaming"
        case "UNPACKING": "Unpacking"
        case "MOVING": "Moving"
        case "EXECUTING_SCRIPT": "Running script"
        case "PP_FINISHED": "Finishing"
        default: nil
        }
    }

    /// Post-processing text: NZBGet's own PostInfoText when set, else the stage name, plus progress (per mille).
    public static func postProcessingStage(status: String, infoText: String, stageProgress: Int) -> String? {
        let base = infoText.isEmpty ? stageName(status) : infoText
        guard let base else { return nil }
        if infoText.isEmpty, stageProgress > 0, stageProgress < 1000 { return "\(base) \(stageProgress / 10)%" }
        return base
    }

    /// History `Status` is "<STATUS>/<detail>", e.g. SUCCESS/ALL, FAILURE/PAR, WARNING/SCRIPT, DELETED/MANUAL.
    public static func historyState(_ status: String) -> DLState {
        switch status.split(separator: "/").first.map(String.init) ?? "" {
        case "SUCCESS", "WARNING": .completed
        case "FAILURE", "DELETED": .error
        default: .unknown
        }
    }

    static func historyMessage(_ status: String) -> String? {
        let parts = status.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return nil }
        let detail: String = switch parts[1] {
        case "PAR": "Repair failed"
        case "UNPACK": "Unpack failed"
        case "MOVE": "Move failed"
        case "SCRIPT": "Post-processing script failed"
        case "HEALTH": "Health too low (articles missing)"
        case "BAD": "Bad download"
        case "FETCH": "Fetching the NZB failed"
        case "SCAN": "NZB couldn't be parsed"
        case "MANUAL": "Deleted manually"
        case "DUPE": "Duplicate"
        case "COPY": "Copy failed"
        case "SPACE": "Not enough disk space"
        case let other: other.capitalized
        }
        switch parts[0] {
        case "FAILURE", "WARNING": return detail
        case "DELETED": return "Deleted: \(detail)"
        default: return nil
        }
    }

    /// NZBGet priority (-100 very low, -50 low, 0 normal, 50 high, 100 very high, 900 force) → -2…2.
    public static func priority(_ p: Int) -> Int {
        switch p {
        case ...(-100): -2
        case ..<0: -1
        case 0: 0
        case 1..<100: 1
        default: 2
        }
    }

    /// -2…2 → NZBGet. 2 is "force", matching the family's "very low…force" scale.
    public static func nzbgetPriority(_ p: Int) -> Int {
        switch p {
        case ...(-2): -100
        case -1: -50
        case 0: 0
        case 1: 50
        default: 900
        }
    }

    public static func queueItem(_ g: JSONValue) -> DLItem {
        let status = g["Status"]?.stringValue ?? ""
        let size = DownloadClientSupport.int64(lo: g["FileSizeLo"], hi: g["FileSizeHi"])
        let remaining = DownloadClientSupport.int64(lo: g["RemainingSizeLo"], hi: g["RemainingSizeHi"])
        let downloaded = max(0, size - remaining)
        let state = queueState(status)
        let cat = g["Category"]?.stringValue ?? ""
        return DLItem(
            id: g["NZBID"]?.stringValue ?? "", name: g["NZBName"]?.stringValue ?? "", protocol: .usenet,
            state: state, rawState: status, progress: size > 0 ? Double(downloaded) / Double(size) : 0,
            size: size, downloaded: downloaded, category: cat.isEmpty ? nil : cat,
            savePath: DownloadClientSupport.nonEmpty(g["DestDir"]?.stringValue),
            priority: g["MaxPriority"]?.intValue.map(priority),
            postProcessingStage: state == .postProcessing
                ? postProcessingStage(status: status, infoText: g["PostInfoText"]?.stringValue ?? "",
                                      stageProgress: g["PostStageProgress"]?.intValue ?? 0) : nil)
    }

    public static func historyItem(_ h: JSONValue) -> DLItem {
        let status = h["Status"]?.stringValue ?? ""
        let size = DownloadClientSupport.int64(lo: h["FileSizeLo"], hi: h["FileSizeHi"])
        let state = historyState(status)
        let cat = h["Category"]?.stringValue ?? ""
        return DLItem(
            id: h["NZBID"]?.stringValue ?? h["ID"]?.stringValue ?? "", name: h["Name"]?.stringValue ?? h["NZBName"]?.stringValue ?? "",
            protocol: .usenet, state: state, rawState: status, progress: state == .completed ? 1 : 0, size: size,
            downloaded: state == .completed ? size : 0, category: cat.isEmpty ? nil : cat,
            savePath: DownloadClientSupport.nonEmpty(h["FinalDir"]?.stringValue) ?? DownloadClientSupport.nonEmpty(h["DestDir"]?.stringValue),
            completedAt: DownloadClientSupport.date(h["HistoryTime"]?.doubleValue),
            priority: h["MaxPriority"]?.intValue.map(priority),
            errorMessage: state == .completed && !status.hasPrefix("WARNING") ? nil : historyMessage(status))
    }

    // MARK: Reading

    public func items() async throws -> [DLItem] {
        async let groupsCall = client.call("listgroups", [0])
        async let statusCall = client.call("status")
        let (groups, status) = try await (groupsCall, statusCall)
        let rate = status["DownloadRate"]?.intValue ?? 0
        var items = (groups.arrayValue ?? []).enumerated().map { i, g in
            var item = Self.queueItem(g)
            item.queuePosition = i + 1
            return item
        }
        // NZBGet reports one global rate; credit it to the downloading job when there's only one.
        let downloading = items.indices.filter { items[$0].state == .downloading }
        if downloading.count == 1 {
            let i = downloading[0]
            items[i].downloadSpeed = rate
            let left = items[i].size - items[i].downloaded
            if rate > 0, left > 0 { items[i].eta = TimeInterval(left / Int64(rate)) }
        }
        return items
    }

    public func history(limit: Int) async throws -> [DLItem] {
        let all = (try await client.call("history", [false]).arrayValue ?? []).map(Self.historyItem)
        return limit > 0 ? Array(all.prefix(limit)) : all
    }

    public func transferInfo() async throws -> DLTransferInfo {
        async let s = client.call("status")
        async let v = client.call("version")
        let (status, version) = try await (s, v)
        let limit = status["DownloadLimit"]?.intValue ?? 0
        return DLTransferInfo(downloadSpeed: status["DownloadRate"]?.intValue ?? 0,
                              downloadLimit: limit > 0 ? limit : nil,
                              freeSpace: DownloadClientSupport.int64(lo: status["FreeDiskSpaceLo"], hi: status["FreeDiskSpaceHi"]),
                              paused: status["DownloadPaused"]?.boolValue, version: version.stringValue)
    }

    /// Categories are `CategoryN.Name` entries of the server config.
    public func categories() async throws -> [String] {
        let config = try await client.call("config").arrayValue ?? []
        return config.compactMap { entry -> String? in
            guard let name = entry["Name"]?.stringValue, name.hasPrefix("Category"), name.hasSuffix(".Name"),
                  let value = entry["Value"]?.stringValue, !value.isEmpty else { return nil }
            return value
        }
    }

    // MARK: Actions

    private func intIDs(_ ids: [String]) -> [Int] { ids.compactMap { Int($0) } }

    public func pause(_ ids: [String]) async throws { try await client.editQueue("GroupPause", ids: intIDs(ids)) }
    public func resume(_ ids: [String]) async throws { try await client.editQueue("GroupResume", ids: intIDs(ids)) }
    /// Without data deletion the job moves to history as deleted; with it, it's removed outright
    /// and its downloaded files are cleaned up.
    public func delete(_ ids: [String], deleteData: Bool) async throws {
        try await client.editQueue(deleteData ? "GroupFinalDelete" : "GroupDelete", ids: intIDs(ids))
    }
    public func pauseAll() async throws { try await client.call("pausedownload") }
    public func resumeAll() async throws { try await client.call("resumedownload") }

    /// `append(NZBFilename, Content, Category, Priority, AddToTop, AddPaused, DupeKey, DupeScore, DupeMode, PPParameters)`.
    private func append(name: String, content: String, options: DLAddOptions) async throws {
        let id = try await client.call("append", [
            .string(name), .string(content), .string(options.category ?? ""),
            .number(Double(Self.nzbgetPriority(options.priority ?? 0))), false, .bool(options.paused),
            "", 0, "SCORE", .array([])
        ])
        if (id.intValue ?? 0) <= 0 { throw APIError.http(status: 200, message: "NZBGet didn't accept the NZB") }
    }

    public func add(url: String, options: DLAddOptions) async throws {
        try await append(name: "", content: url, options: options)
    }

    public func add(file: Data, filename: String, options: DLAddOptions) async throws {
        try await append(name: filename, content: file.base64EncodedString(), options: options)
    }

    public func setCategory(_ ids: [String], category: String?) async throws {
        try await client.editQueue("GroupSetCategory", category ?? "", ids: intIDs(ids))
    }

    public func setPriority(_ ids: [String], priority: Int) async throws {
        try await client.editQueue("GroupSetPriority", String(Self.nzbgetPriority(priority)), ids: intIDs(ids))
    }

    public func moveInQueue(_ ids: [String], toTop: Bool) async throws {
        try await client.editQueue(toTop ? "GroupMoveTop" : "GroupMoveBottom", ids: intIDs(ids))
    }

    /// `rate` takes KiB/s; 0 is unlimited.
    public func setGlobalLimits(download: Int?, upload: Int?) async throws {
        let kib = download.map { $0 > 0 ? max(1, $0 / 1024) : 0 } ?? 0
        try await client.call("rate", [.number(Double(kib))])
    }

    public func files(_ id: String) async throws -> [DLFile] {
        guard let nzb = Int(id) else { return [] }
        return (try await client.call("listfiles", [0, 0, .number(Double(nzb))]).arrayValue ?? []).enumerated().map { i, f in
            let size = DownloadClientSupport.int64(lo: f["FileSizeLo"], hi: f["FileSizeHi"])
            let left = DownloadClientSupport.int64(lo: f["RemainingSizeLo"], hi: f["RemainingSizeHi"])
            return DLFile(id: f["ID"]?.intValue ?? i, path: f["Filename"]?.stringValue ?? "", size: size,
                          progress: size > 0 ? Double(size - left) / Double(size) : 0,
                          priority: f["Paused"]?.boolValue == true ? -1 : 0)
        }
    }

    // MARK: History

    /// Retries the failed parts; falls back to a full redownload when there is nothing partial to retry.
    public func retry(_ ids: [String]) async throws {
        do {
            try await client.editQueue("HistoryRetryFailed", ids: intIDs(ids))
        } catch {
            try await client.editQueue("HistoryRedownload", ids: intIDs(ids))
        }
    }

    public func deleteHistory(_ ids: [String], deleteData: Bool) async throws {
        try await client.editQueue("HistoryFinalDelete", ids: intIDs(ids))
    }
}
