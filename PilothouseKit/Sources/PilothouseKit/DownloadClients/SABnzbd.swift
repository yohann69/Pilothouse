import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// SABnzbd API (`/api?mode=…&output=json&apikey=…`).
public final class SABnzbdClient: Sendable {
    public let http: HTTPClient
    let apiKey: String
    let apiPath: String

    public init(config: ServiceConfig) {
        let (c, path) = DownloadClientSupport.splitEndpoint(config, defaultPath: "/api", suffixes: ["/api"])
        http = HTTPClient(config: c)
        apiKey = config.apiKey
        apiPath = path
    }

    /// Calls `mode` with extra parameters and returns the JSON answer.
    @discardableResult
    public func call(_ mode: String, _ params: [(String, String)] = [], body: RequestBody = .none) async throws -> JSONValue {
        let query = [("mode", mode), ("output", "json"), ("apikey", apiKey)] + params
        let (data, _) = try await http.send(body.isNone ? .get : .post, apiPath, query: query, body: body)
        let json = try HTTPClient.decode(JSONValue.self, from: data, path: "\(apiPath)?mode=\(mode)")
        if json["status"]?.boolValue == false || json["error"]?.stringValue != nil {
            let msg = json["error"]?.stringValue ?? "Request failed"
            if msg.localizedCaseInsensitiveContains("api key") { throw APIError.unauthorized(http.config.name) }
            throw APIError.http(status: 200, message: msg)
        }
        return json
    }

    public func version() async throws -> String {
        try await call("version")["version"]?.stringValue ?? ""
    }
    public func queue(limit: Int = 0) async throws -> JSONValue {
        try await call("queue", limit > 0 ? [("limit", String(limit))] : [])["queue"] ?? .null
    }
    public func history(limit: Int) async throws -> JSONValue {
        try await call("history", limit > 0 ? [("limit", String(limit))] : [])["history"] ?? .null
    }
}

extension RequestBody {
    var isNone: Bool { if case .none = self { return true }; return false }
}

/// SABnzbd behind the download-client family contract.
public struct SABnzbdDownloadProvider: DownloadClientProvider {
    public let client: SABnzbdClient
    public var kind: ServiceKind { .sabnzbd }
    public var capabilities: DLCapabilities {
        [.pauseResume, .pauseAll, .deleteWithData, .categories, .queueOrder, .priority, .globalLimits, .files, .rename,
         .addURL, .addFile, .history, .retry]
    }

    public init(client: SABnzbdClient) { self.client = client }
    public init(config: ServiceConfig) { client = SABnzbdClient(config: config) }

    // MARK: Mapping

    /// Queue slot status.
    public static func queueState(_ s: String) -> DLState {
        switch s {
        case "Downloading": .downloading
        case "Paused": .paused
        case "Queued", "Grabbing", "Fetching", "Propagating", "Idle": .queued
        case "Checking", "QuickCheck": .checking
        case "Verifying", "Repairing", "Extracting", "Moving", "Running": .postProcessing
        case "Completed": .completed
        case "Failed": .error
        default: .unknown
        }
    }

    /// History slot status.
    public static func historyState(_ s: String) -> DLState {
        switch s {
        case "Completed": .completed
        case "Failed": .error
        case "Queued", "QuickCheck", "Verifying", "Repairing", "Fetching", "Extracting", "Moving", "Running": .postProcessing
        case "Deleted": .error
        default: .unknown
        }
    }

    /// Human post-processing stage for a history slot still being processed.
    public static func postProcessingStage(status: String, actionLine: String) -> String? {
        if !actionLine.isEmpty { return actionLine }
        switch status {
        case "Queued": return "Waiting for post-processing"
        case "QuickCheck": return "Quick check"
        case "Verifying": return "Verifying"
        case "Repairing": return "Repairing"
        case "Extracting": return "Extracting"
        case "Moving": return "Moving"
        case "Running": return "Running script"
        case "Fetching": return "Fetching extra blocks"
        default: return nil
        }
    }

    /// SAB priority (-2 paused, -1 low, 0 normal, 1 high, 2 force), as a number or a label.
    public static func priority(_ v: JSONValue?) -> Int? {
        guard let v else { return nil }
        if case .number(let n) = v { return Int(n) }
        switch v.stringValue ?? "" {
        case "Force": return 2
        case "High": return 1
        case "Normal": return 0
        case "Low": return -1
        case "Paused", "Stop": return -2
        case let s: return Int(s)
        }
    }

    /// Normalized → SAB. -2 would pause the job in SAB, so the lowest we set is Low (-1).
    static func sabPriority(_ p: Int) -> Int { max(-1, min(2, p)) }

    static func parseTimeLeft(_ s: String) -> TimeInterval? {
        // "1:02:03:04" (d:h:m:s) or "0:12:34"
        let parts = s.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        guard !parts.isEmpty, parts.count <= 4 else { return nil }
        let weights: [Double] = [86_400, 3_600, 60, 1].suffix(parts.count)
        let t = zip(parts, weights).reduce(0) { $0 + $1.0 * $1.1 }
        return t > 0 ? t : nil
    }

    static func mb(_ v: JSONValue?) -> Int64 { Int64(((v?.doubleValue) ?? 0) * 1_048_576) }

    public static func queueItem(_ s: JSONValue, speed: Int = 0) -> DLItem {
        let status = s["status"]?.stringValue ?? ""
        let size = mb(s["mb"]), left = mb(s["mbleft"])
        let cat = s["cat"]?.stringValue ?? ""
        let state = queueState(status)
        return DLItem(
            id: s["nzo_id"]?.stringValue ?? "", name: s["filename"]?.stringValue ?? "", protocol: .usenet,
            state: state, rawState: status, progress: (s["percentage"]?.doubleValue ?? 0) / 100,
            size: size, downloaded: max(0, size - left), downloadSpeed: state == .downloading ? speed : 0,
            eta: state == .downloading ? parseTimeLeft(s["timeleft"]?.stringValue ?? "") : nil,
            category: cat.isEmpty || cat == "*" ? nil : cat,
            tags: s["labels"]?.arrayValue?.compactMap(\.stringValue) ?? [],
            addedAt: DownloadClientSupport.date(s["time_added"]?.doubleValue),
            queuePosition: s["index"]?.intValue.map { $0 + 1 }, priority: priority(s["priority"]))
    }

    public static func historyItem(_ s: JSONValue) -> DLItem {
        let status = s["status"]?.stringValue ?? ""
        let cat = s["category"]?.stringValue ?? ""
        let state = historyState(status)
        let fail = s["fail_message"]?.stringValue ?? ""
        let size = s["bytes"]?.int64Value ?? 0
        return DLItem(
            id: s["nzo_id"]?.stringValue ?? "", name: s["name"]?.stringValue ?? "", protocol: .usenet,
            state: state, rawState: status, progress: state == .completed ? 1 : 0, size: size,
            downloaded: s["downloaded"]?.int64Value ?? (state == .completed ? size : 0),
            category: cat.isEmpty || cat == "*" ? nil : cat,
            savePath: DownloadClientSupport.nonEmpty(s["storage"]?.stringValue),
            completedAt: state == .completed ? DownloadClientSupport.date(s["completed"]?.doubleValue) : nil,
            errorMessage: state == .error ? (fail.isEmpty ? status : fail) : nil,
            postProcessingStage: state == .postProcessing
                ? postProcessingStage(status: status, actionLine: s["action_line"]?.stringValue ?? "") : nil)
    }

    // MARK: Reading

    /// The queue plus jobs still being post-processed (they live in SAB's history).
    public func items() async throws -> [DLItem] {
        async let q = client.queue()
        async let h = client.history(limit: 50)
        let (queue, history) = try await (q, h)
        let speed = Int((queue["kbpersec"]?.doubleValue ?? 0) * 1024)
        let queued = (queue["slots"]?.arrayValue ?? []).map { Self.queueItem($0, speed: speed) }
        let processing = (history["slots"]?.arrayValue ?? []).map(Self.historyItem).filter { $0.state == .postProcessing }
        return queued + processing
    }

    public func history(limit: Int) async throws -> [DLItem] {
        (try await client.history(limit: limit)["slots"]?.arrayValue ?? []).map(Self.historyItem)
    }

    public func transferInfo() async throws -> DLTransferInfo {
        let q = try await client.queue(limit: 1)
        let limit = q["speedlimit_abs"]?.doubleValue ?? 0
        let gb = q["diskspace1"]?.doubleValue
        return DLTransferInfo(downloadSpeed: Int((q["kbpersec"]?.doubleValue ?? 0) * 1024),
                              downloadLimit: limit > 0 ? Int(limit) : nil,
                              freeSpace: gb.map { Int64($0 * 1_073_741_824) },
                              paused: q["paused"]?.boolValue, version: q["version"]?.stringValue)
    }

    public func categories() async throws -> [String] {
        (try await client.call("get_cats")["categories"]?.arrayValue ?? []).compactMap(\.stringValue).filter { $0 != "*" }
    }

    // MARK: Actions

    public func pause(_ ids: [String]) async throws {
        try await client.call("queue", [("name", "pause"), ("value", ids.joined(separator: ","))])
    }
    public func resume(_ ids: [String]) async throws {
        try await client.call("queue", [("name", "resume"), ("value", ids.joined(separator: ","))])
    }
    public func delete(_ ids: [String], deleteData: Bool) async throws {
        try await client.call("queue", [("name", "delete"), ("value", ids.joined(separator: ",")), ("del_files", deleteData ? "1" : "0")])
    }
    public func pauseAll() async throws { try await client.call("pause") }
    public func resumeAll() async throws { try await client.call("resume") }

    private func addParams(_ o: DLAddOptions) -> [(String, String)] {
        var p: [(String, String)] = []
        if let c = o.category, !c.isEmpty { p.append(("cat", c)) }
        // Priority -2 adds the job paused.
        if o.paused { p.append(("priority", "-2")) } else if let pr = o.priority { p.append(("priority", String(Self.sabPriority(pr)))) }
        return p
    }

    public func add(url: String, options: DLAddOptions) async throws {
        try await client.call("addurl", [("name", url)] + addParams(options))
    }

    public func add(file: Data, filename: String, options: DLAddOptions) async throws {
        let body = DownloadClientSupport.multipart(fields: [], fileField: "name", filename: filename,
                                                   contentType: "application/x-nzb", data: file)
        try await client.call("addfile", addParams(options), body: body)
    }

    public func setCategory(_ ids: [String], category: String?) async throws {
        for id in ids { try await client.call("change_cat", [("value", id), ("value2", category ?? "*")]) }
    }

    public func setPriority(_ ids: [String], priority: Int) async throws {
        for id in ids {
            try await client.call("queue", [("name", "priority"), ("value", id), ("value2", String(Self.sabPriority(priority)))])
        }
    }

    public func moveInQueue(_ ids: [String], toTop: Bool) async throws {
        // `noofslots_total` isn't reliable across versions (0 on 5.1 with paused jobs); count the slots.
        let count = toTop ? 0 : (try await client.queue()["slots"]?.arrayValue?.count ?? 0)
        // Moving to the top in reverse keeps the selection's relative order.
        for id in toTop ? ids.reversed() : ids {
            try await client.call("switch", [("value", id), ("value2", String(toTop ? 0 : max(0, count - 1)))])
        }
    }

    /// Absolute limit in KiB/s ("…K"); 0 removes it.
    public func setGlobalLimits(download: Int?, upload: Int?) async throws {
        let value = download.map { $0 > 0 ? "\(max(1, $0 / 1024))K" : "0" } ?? "0"
        try await client.call("config", [("name", "speedlimit"), ("value", value)])
    }

    public func rename(_ id: String, to name: String) async throws {
        try await client.call("queue", [("name", "rename"), ("value", id), ("value2", name)])
    }

    public func files(_ id: String) async throws -> [DLFile] {
        (try await client.call("get_files", [("value", id)])["files"]?.arrayValue ?? []).enumerated().map { i, f in
            let size = f["bytes"]?.int64Value ?? Self.mb(f["mb"])
            let left = Self.mb(f["mbleft"])
            return DLFile(id: i, path: f["filename"]?.stringValue ?? "", size: size,
                          progress: size > 0 ? max(0, Double(size - left) / Double(size)) : 0, priority: 0)
        }
    }

    // MARK: History

    public func retry(_ ids: [String]) async throws {
        for id in ids { try await client.call("retry", [("value", id)]) }
    }

    public func deleteHistory(_ ids: [String], deleteData: Bool) async throws {
        try await client.call("history", [("name", "delete"), ("value", ids.joined(separator: ",")), ("del_files", deleteData ? "1" : "0")])
    }
}
