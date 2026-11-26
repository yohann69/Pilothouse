import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Schema-driven "provider" resources shared by every Servarr app: indexers, indexer proxies,
/// applications, download clients, notifications, import lists, metadata, connections…
/// They all expose list / schema / create / update / delete / test with a `fields` array.
public enum ArrResource: String, Sendable, Hashable, CaseIterable {
    case indexer, indexerProxy = "indexerproxy", application = "applications", downloadClient = "downloadclient",
         notification, importList = "importlist", metadata, autoTagging = "autotagging"

    public var title: String {
        switch self {
        case .indexer: "Indexers"
        case .indexerProxy: "Indexer Proxies"
        case .application: "Applications"
        case .downloadClient: "Download Clients"
        case .notification: "Connections"
        case .importList: "Import Lists"
        case .metadata: "Metadata"
        case .autoTagging: "Auto Tagging"
        }
    }
    public var singular: String {
        switch self {
        case .indexer: "Indexer"
        case .indexerProxy: "Proxy"
        case .application: "Application"
        case .downloadClient: "Download Client"
        case .notification: "Connection"
        case .importList: "Import List"
        case .metadata: "Metadata"
        case .autoTagging: "Auto Tag"
        }
    }
}

/// One configurable field of a provider.
public struct ArrField: Sendable, Hashable, Identifiable {
    public struct Option: Sendable, Hashable, Identifiable {
        public var value: JSONValue
        public var name: String
        public var hint: String?
        public var id: String { value.stringValue ?? name }
    }
    public var order: Int
    public var name: String
    public var label: String
    public var type: String          // textbox, password, number, checkbox, select, tag, path, filePath, url, info, device, oAuth, cardigannCaptcha, keyValueList…
    public var value: JSONValue
    public var advanced: Bool
    public var hidden: Bool
    public var helpText: String?
    public var helpLink: String?
    public var unit: String?
    public var isFloat: Bool
    public var options: [Option]
    public var privacy: String?
    public var id: String { name }

    init(_ j: JSONValue) {
        order = j["order"]?.intValue ?? 0
        name = j["name"]?.stringValue ?? ""
        label = j["label"]?.stringValue ?? name
        type = j["type"]?.stringValue ?? "textbox"
        value = j["value"] ?? .null
        advanced = j["advanced"]?.boolValue ?? false
        let h = j["hidden"]?.stringValue ?? ""
        hidden = h == "hidden" || h == "true"
        helpText = j["helpText"]?.stringValue
        helpLink = j["helpLink"]?.stringValue
        unit = j["unit"]?.stringValue
        isFloat = j["isFloat"]?.boolValue ?? false
        privacy = j["privacy"]?.stringValue
        options = (j["selectOptions"]?.arrayValue ?? []).map {
            Option(value: $0["value"] ?? .null, name: $0["name"]?.stringValue ?? $0["value"]?.stringValue ?? "", hint: $0["hint"]?.stringValue)
        }
    }

    public var isSecret: Bool { type == "password" || privacy == "password" || privacy == "apiKey" }
}

/// A provider instance or a schema template, kept as raw JSON so edits round-trip losslessly.
public struct ArrProvider: Sendable, Hashable, Identifiable {
    public var raw: JSONValue

    public init(raw: JSONValue) { self.raw = raw }

    public var id: Int? { raw["id"]?.intValue }
    public var name: String {
        get { raw["name"]?.stringValue ?? implementationName }
        set { raw["name"] = .string(newValue) }
    }
    /// Title for catalog entries: the definition's own name ("YTS"), else the implementation ("Transmission").
    public var catalogName: String {
        if let n = raw["name"]?.stringValue, !n.isEmpty { return n }
        return implementationName
    }
    /// Stable identity of a schema template (indexer definitions share one implementation).
    public var catalogKey: String {
        [raw["definitionName"]?.stringValue, implementation, raw["name"]?.stringValue].compactMap { $0 }.joined(separator: "/")
    }
    public var implementation: String { raw["implementation"]?.stringValue ?? "" }
    public var implementationName: String { raw["implementationName"]?.stringValue ?? raw["definitionName"]?.stringValue ?? implementation }
    public var enable: Bool {
        get { raw["enable"]?.boolValue ?? true }
        set { raw["enable"] = .bool(newValue) }
    }
    public var priority: Int? {
        get { raw["priority"]?.intValue }
        set {
            if let v = newValue { raw["priority"] = JSONValue(v) } else { raw["priority"] = .null }
        }
    }
    public var tags: [Int] {
        get { raw["tags"]?.arrayValue?.compactMap(\.intValue) ?? [] }
        set { raw["tags"] = JSONValue(newValue) }
    }
    public var `protocol`: String? { raw["protocol"]?.stringValue }
    public var privacy: String? { raw["privacy"]?.stringValue }
    public var language: String? { raw["language"]?.stringValue }
    public var description: String? { raw["description"]?.stringValue }
    public var infoLink: String? { raw["infoLink"]?.stringValue }
    public var urls: [String] { raw["indexerUrls"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
    public var presets: [ArrProvider] { raw["presets"]?.arrayValue?.map(ArrProvider.init(raw:)) ?? [] }

    /// Fields sorted by `order`. Base-URL selects without options get the indexer's URLs.
    public var fields: [ArrField] {
        (raw["fields"]?.arrayValue ?? []).map(ArrField.init).map { f in
            var f = f
            if f.type == "select", f.options.isEmpty, f.name == "baseUrl" {
                f.options = urls.map { .init(value: .string($0), name: $0, hint: nil) }
            }
            return f
        }.sorted { $0.order < $1.order }
    }

    public func value(_ field: String) -> JSONValue? {
        raw["fields"]?.arrayValue?.first { $0["name"]?.stringValue == field }?["value"]
    }

    public mutating func setValue(_ field: String, _ value: JSONValue) {
        guard case .array(var list)? = raw["fields"] else { return }
        if let i = list.firstIndex(where: { $0["name"]?.stringValue == field }) {
            list[i]["value"] = value
            raw["fields"] = .array(list)
        }
    }

    /// Top-level booleans like `onGrab`, `enableRss`, `syncLevel`…
    public subscript(key: String) -> JSONValue? {
        get { raw[key] }
        set { raw[key] = newValue }
    }
}

public struct ArrAppProfile: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var name: String
    public var enableRss: Bool
    public var enableAutomaticSearch: Bool
    public var enableInteractiveSearch: Bool
    public var minimumSeeders: Int

    public init(id: Int, name: String, enableRss: Bool, enableAutomaticSearch: Bool, enableInteractiveSearch: Bool, minimumSeeders: Int) {
        self.id = id; self.name = name; self.enableRss = enableRss
        self.enableAutomaticSearch = enableAutomaticSearch; self.enableInteractiveSearch = enableInteractiveSearch
        self.minimumSeeders = minimumSeeders
    }
}

public extension ArrClient {
    // MARK: Schema-driven providers

    func providers(_ r: ArrResource) async throws -> [ArrProvider] {
        try await get([JSONValue].self, r.rawValue).map(ArrProvider.init(raw:))
    }

    func schema(_ r: ArrResource) async throws -> [ArrProvider] {
        try await get([JSONValue].self, "\(r.rawValue)/schema").map(ArrProvider.init(raw:))
    }

    @discardableResult
    func create(_ r: ArrResource, _ p: ArrProvider, forceSave: Bool = false) async throws -> ArrProvider {
        var body = p.raw
        body["id"] = nil
        return ArrProvider(raw: try await post(r.rawValue, body, query: forceSave ? [("forceSave", "true")] : []))
    }

    @discardableResult
    func update(_ r: ArrResource, _ p: ArrProvider, forceSave: Bool = false) async throws -> ArrProvider {
        guard let id = p.id else { throw APIError.decoding("Missing id") }
        return ArrProvider(raw: try await put("\(r.rawValue)/\(id)", p.raw, query: forceSave ? [("forceSave", "true")] : []))
    }

    func delete(_ r: ArrResource, id: Int) async throws { try await delete("\(r.rawValue)/\(id)") }

    /// Validates a provider (connection, credentials). Throws with the server's validation messages.
    func test(_ r: ArrResource, _ p: ArrProvider) async throws { try await post("\(r.rawValue)/test", p.raw) }

    func testAll(_ r: ArrResource) async throws -> JSONValue { try await post("\(r.rawValue)/testall", [:]) }

    /// Bulk edit (enable, priority, tags with applyTags add/remove/replace).
    func bulkEdit(_ r: ArrResource, ids: [Int], enable: Bool? = nil, priority: Int? = nil, appProfileID: Int? = nil,
                  tags: [Int]? = nil, applyTags: String = "add") async throws {
        var body: [String: JSONValue] = ["ids": JSONValue(ids)]
        if let enable { body["enable"] = .bool(enable) }
        if let priority { body["priority"] = JSONValue(priority) }
        if let appProfileID { body["appProfileId"] = JSONValue(appProfileID) }
        if let tags { body["tags"] = JSONValue(tags); body["applyTags"] = .string(applyTags) }
        try await put("\(r.rawValue)/bulk", .object(body))
    }

    func bulkDelete(_ r: ArrResource, ids: [Int]) async throws {
        try await delete("\(r.rawValue)/bulk", body: ["ids": JSONValue(ids)])
    }

    /// Provider actions (e.g. dynamic select options, OAuth start).
    func action(_ r: ArrResource, name: String, provider: ArrProvider) async throws -> JSONValue {
        try await post("\(r.rawValue)/action/\(name)", provider.raw)
    }

    // MARK: Tags

    func deleteTag(id: Int) async throws { try await delete("tag/\(id)") }
    func renameTag(_ tag: ArrTag) async throws { try await put("tag/\(tag.id)", ["id": JSONValue(tag.id), "label": .string(tag.label)]) }
    func tagDetails() async throws -> JSONValue { try await raw("tag/detail") }

    // MARK: Host config, backups, updates

    func hostConfig() async throws -> JSONValue { try await raw("config/host") }
    func setHostConfig(_ c: JSONValue) async throws {
        guard let id = c["id"]?.intValue else { return }
        try await put("config/host/\(id)", c)
    }
    func backups() async throws -> JSONValue { try await raw("system/backup") }
    func deleteBackup(id: Int) async throws { try await delete("system/backup/\(id)") }
    func updates() async throws -> JSONValue { try await raw("update") }
}

public extension ProwlarrClient {
    func appProfiles() async throws -> [ArrAppProfile] { try await get([ArrAppProfile].self, "appprofile") }
    func saveAppProfile(_ p: ArrAppProfile) async throws {
        let body = try JSONCoding.decoder.decode(JSONValue.self, from: JSONCoding.encoder.encode(p))
        if p.id > 0 { try await put("appprofile/\(p.id)", body) } else {
            var b = body; b["id"] = nil
            try await post("appprofile", b)
        }
    }
    func deleteAppProfile(id: Int) async throws { try await delete("appprofile/\(id)") }

    /// Stats for a date range (charts).
    func indexerStats(from: Date, to: Date) async throws -> ProwlarrIndexerStats {
        try await get(ProwlarrIndexerStats.self, "indexerstats", query: [("startDate", from.formatted(.iso8601)), ("endDate", to.formatted(.iso8601))])
    }
}

// MARK: - Profiles, formats, folders, blocklist, exclusions, config (Radarr / Sonarr / Lidarr / Prowlarr)

public extension ArrClient {
    // Quality profiles (full JSON, lossless round trip)
    func qualityProfilesRaw() async throws -> [JSONValue] { try await get([JSONValue].self, "qualityprofile") }
    func qualityProfileSchema() async throws -> JSONValue { try await raw("qualityprofile/schema") }
    @discardableResult
    func saveQualityProfile(_ p: JSONValue) async throws -> JSONValue {
        if let id = p["id"]?.intValue, id > 0 { return try await put("qualityprofile/\(id)", p) }
        var b = p; b["id"] = nil
        return try await post("qualityprofile", b)
    }
    func deleteQualityProfile(id: Int) async throws { try await delete("qualityprofile/\(id)") }

    // Custom formats
    func customFormats() async throws -> [JSONValue] { try await get([JSONValue].self, "customformat") }
    func customFormatSchema() async throws -> [JSONValue] { try await get([JSONValue].self, "customformat/schema") }
    @discardableResult
    func saveCustomFormat(_ f: JSONValue) async throws -> JSONValue {
        if let id = f["id"]?.intValue, id > 0 { return try await put("customformat/\(id)", f) }
        var b = f; b["id"] = nil
        return try await post("customformat", b)
    }
    func deleteCustomFormat(id: Int) async throws { try await delete("customformat/\(id)") }

    // Root folders
    @discardableResult
    func addRootFolder(path: String, extra: [String: JSONValue] = [:]) async throws -> JSONValue {
        var body = extra
        body["path"] = .string(path)
        if body["name"] == nil { body["name"] = .string(URL(fileURLWithPath: path).lastPathComponent) }
        return try await post("rootfolder", .object(body))
    }
    func deleteRootFolder(id: Int) async throws { try await delete("rootfolder/\(id)") }

    // Blocklist
    func removeFromBlocklist(ids: [Int]) async throws {
        if ids.count == 1 { try await delete("blocklist/\(ids[0])") } else { try await delete("blocklist/bulk", body: ["ids": JSONValue(ids)]) }
    }
    /// Removes every blocklist entry (fetching ids page by page).
    func clearBlocklist() async throws {
        var ids: [Int] = []
        var page = 1
        while true {
            let r = try await blocklist(page: page, pageSize: 250)
            let records = r["records"]?.arrayValue ?? []
            ids += records.compactMap { $0["id"]?.intValue }
            if records.count < 250 { break }
            page += 1
        }
        if !ids.isEmpty { try await removeFromBlocklist(ids: ids) }
    }

    // Import list exclusions (Radarr < 5 calls them "exclusions")
    func importExclusions() async throws -> [JSONValue] {
        if let v = try? await get([JSONValue].self, "importlistexclusion") { return v }
        return try await get([JSONValue].self, "exclusions")
    }
    func deleteImportExclusion(id: Int) async throws {
        do { try await delete("importlistexclusion/\(id)") } catch { try await delete("exclusions/\(id)") }
    }

    // Config sections: naming, mediamanagement, host, ui, indexer, downloadclient…
    func config(_ section: String) async throws -> JSONValue { try await raw("config/\(section)") }
    func setConfig(_ section: String, _ value: JSONValue) async throws {
        if let id = value["id"]?.intValue { try await put("config/\(section)/\(id)", value) } else { try await put("config/\(section)", value) }
    }
    /// Example file names for the current (or proposed) naming config.
    func namingExamples(_ naming: JSONValue) async throws -> JSONValue {
        let q: [(String, String)] = (naming.objectValue ?? [:]).compactMap { k, v in
            switch v {
            case .string(let s): (k, s)
            case .bool(let b): (k, b ? "true" : "false")
            case .number(let n): (k, String(Int(n)))
            default: nil
            }
        }
        return try await raw("config/naming/examples", query: q)
    }

    // Backups & updates
    func createBackup() async throws { _ = try await command("Backup") }
    func restoreBackup(id: Int) async throws { try await post("system/backup/restore/\(id)", [:]) }
    func installUpdate() async throws { _ = try await command("ApplicationUpdate") }
}
