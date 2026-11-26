import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - RSS

public struct QBRSSArticle: Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var link: String?
    public var torrentURL: String?
    public var description: String?
    public var date: Date?
    public var isRead: Bool
    public var downloadURL: String? { torrentURL ?? link }

    init(_ j: JSONValue) {
        id = j["id"]?.stringValue ?? UUID().uuidString
        title = j["title"]?.stringValue ?? ""
        link = j["link"]?.stringValue
        torrentURL = j["torrentURL"]?.stringValue
        description = j["description"]?.stringValue
        isRead = j["isRead"]?.boolValue ?? false
        date = j["date"]?.stringValue.flatMap(QBRSSArticle.parseDate)
    }

    static func parseDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss Z", "yyyy-MM-dd'T'HH:mm:ssZ"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return ISO8601DateFormatter().date(from: s)
    }
}

/// A node of the RSS tree: a folder or a feed. `path` uses qBittorrent's backslash separator.
public struct QBRSSNode: Sendable, Hashable, Identifiable {
    public var path: String
    public var name: String
    public var isFolder: Bool
    public var url: String?
    public var uid: String?
    public var title: String?
    public var lastBuildDate: String?
    public var isLoading: Bool
    public var hasError: Bool
    public var articles: [QBRSSArticle]
    public var children: [QBRSSNode]?
    public var id: String { path }
    public var unreadCount: Int {
        isFolder ? (children ?? []).reduce(0) { $0 + $1.unreadCount } : articles.filter { !$0.isRead }.count
    }
    public var allFeeds: [QBRSSNode] { isFolder ? (children ?? []).flatMap(\.allFeeds) : [self] }

    static func tree(_ j: JSONValue, parent: String = "") -> [QBRSSNode] {
        guard let obj = j.objectValue else { return [] }
        return obj.map { name, v -> QBRSSNode in
            let path = parent.isEmpty ? name : parent + "\\" + name
            let isFeed = v["uid"] != nil || v["url"] != nil
            if isFeed {
                return QBRSSNode(path: path, name: name, isFolder: false, url: v["url"]?.stringValue, uid: v["uid"]?.stringValue,
                                 title: v["title"]?.stringValue, lastBuildDate: v["lastBuildDate"]?.stringValue,
                                 isLoading: v["isLoading"]?.boolValue ?? false, hasError: v["hasError"]?.boolValue ?? false,
                                 articles: (v["articles"]?.arrayValue ?? []).map(QBRSSArticle.init), children: nil)
            }
            return QBRSSNode(path: path, name: name, isFolder: true, url: nil, uid: nil, title: nil, lastBuildDate: nil,
                             isLoading: false, hasError: false, articles: [], children: tree(v, parent: path))
        }
        .sorted { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) }
    }
}

/// An RSS auto-download rule, kept as raw JSON so unknown fields round-trip.
public struct QBRSSRule: Sendable, Hashable, Identifiable {
    public var name: String
    public var raw: JSONValue
    public var id: String { name }

    public init(name: String, raw: JSONValue = .object([:])) {
        self.name = name
        var r = raw
        for (k, v) in QBRSSRule.defaults where r[k] == nil { r[k] = v }
        self.raw = r
    }

    static let defaults: [String: JSONValue] = [
        "enabled": .bool(true), "mustContain": .string(""), "mustNotContain": .string(""), "useRegex": .bool(false),
        "episodeFilter": .string(""), "smartFilter": .bool(false), "affectedFeeds": .array([]), "ignoreDays": .number(0),
        "assignedCategory": .string(""), "savePath": .string(""), "addPaused": .null,
    ]

    private func s(_ k: String) -> String { raw[k]?.stringValue ?? "" }
    public var enabled: Bool { get { raw["enabled"]?.boolValue ?? true } set { raw["enabled"] = .bool(newValue) } }
    public var mustContain: String { get { s("mustContain") } set { raw["mustContain"] = .string(newValue) } }
    public var mustNotContain: String { get { s("mustNotContain") } set { raw["mustNotContain"] = .string(newValue) } }
    public var useRegex: Bool { get { raw["useRegex"]?.boolValue ?? false } set { raw["useRegex"] = .bool(newValue) } }
    public var episodeFilter: String { get { s("episodeFilter") } set { raw["episodeFilter"] = .string(newValue) } }
    public var smartFilter: Bool { get { raw["smartFilter"]?.boolValue ?? false } set { raw["smartFilter"] = .bool(newValue) } }
    public var ignoreDays: Int { get { raw["ignoreDays"]?.intValue ?? 0 } set { raw["ignoreDays"] = JSONValue(newValue) } }
    public var affectedFeeds: [String] {
        get { raw["affectedFeeds"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
        set { raw["affectedFeeds"] = .array(newValue.map { .string($0) }) }
    }
    /// Category: qBittorrent 5 stores it in torrentParams.category, older versions in assignedCategory.
    public var category: String {
        get { raw["torrentParams"]?["category"]?.stringValue ?? s("assignedCategory") }
        set {
            raw["assignedCategory"] = .string(newValue)
            if raw["torrentParams"]?.objectValue != nil { raw["torrentParams"]?["category"] = .string(newValue) }
        }
    }
    public var savePath: String {
        get { raw["torrentParams"]?["save_path"]?.stringValue ?? s("savePath") }
        set {
            raw["savePath"] = .string(newValue)
            if raw["torrentParams"]?.objectValue != nil { raw["torrentParams"]?["save_path"] = .string(newValue) }
        }
    }
    /// nil = use global setting.
    public var addPaused: Bool? {
        get { raw["torrentParams"]?["stopped"]?.boolValue ?? raw["addPaused"]?.boolValue }
        set {
            raw["addPaused"] = newValue.map { .bool($0) } ?? .null
            if raw["torrentParams"]?.objectValue != nil { raw["torrentParams"]?["stopped"] = newValue.map { .bool($0) } ?? .null }
        }
    }
    public var lastMatch: String? { raw["lastMatch"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
}

// MARK: - Search

public struct QBSearchPlugin: Sendable, Hashable, Identifiable {
    public var name: String
    public var fullName: String
    public var version: String
    public var url: String
    public var enabled: Bool
    public var categories: [(id: String, name: String)]
    public var id: String { name }

    public static func == (a: Self, b: Self) -> Bool { a.name == b.name && a.version == b.version && a.enabled == b.enabled }
    public func hash(into h: inout Hasher) { h.combine(name); h.combine(version); h.combine(enabled) }

    init(_ j: JSONValue) {
        name = j["name"]?.stringValue ?? ""
        fullName = j["fullName"]?.stringValue ?? name
        version = j["version"]?.stringValue ?? ""
        url = j["url"]?.stringValue ?? ""
        enabled = j["enabled"]?.boolValue ?? false
        categories = (j["supportedCategories"]?.arrayValue ?? []).compactMap { c in
            if let s = c.stringValue { return (s, s.capitalized) }
            guard let id = c["id"]?.stringValue else { return nil }
            return (id, c["name"]?.stringValue ?? id)
        }
    }
}

public struct QBSearchResult: Sendable, Hashable, Identifiable {
    public var name: String
    public var fileURL: String
    public var descrLink: String?
    public var size: Int64
    public var seeders: Int
    public var leechers: Int
    public var siteURL: String?
    public var pubDate: Date?
    public var engine: String?
    public var id: String { fileURL + name }

    init(_ j: JSONValue) {
        name = j["fileName"]?.stringValue ?? ""
        fileURL = j["fileUrl"]?.stringValue ?? ""
        descrLink = j["descrLink"]?.stringValue
        size = Int64(j["fileSize"]?.doubleValue ?? -1)
        seeders = j["nbSeeders"]?.intValue ?? -1
        leechers = j["nbLeechers"]?.intValue ?? -1
        siteURL = j["siteUrl"]?.stringValue
        engine = j["engineName"]?.stringValue
        if let t = j["pubDate"]?.doubleValue, t > 0 { pubDate = Date(timeIntervalSince1970: t) }
    }
}

public struct QBSearchPage: Sendable {
    public var results: [QBSearchResult]
    public var running: Bool
    public var total: Int
}

// MARK: - Torrent creator

public struct QBTorrentCreation: Sendable, Hashable {
    public var sourcePath: String
    public var format: String = "hybrid"          // v1 | v2 | hybrid
    public var pieceSize: Int = 0                 // 0 = auto
    public var isPrivate = false
    public var startSeeding = true
    public var trackers: [String] = []
    public var urlSeeds: [String] = []
    public var comment = ""
    public var source = ""
    public var torrentFilePath: String?
    public init(sourcePath: String) { self.sourcePath = sourcePath }
}

public struct QBCreatorTask: Sendable, Hashable, Identifiable {
    public var id: String
    public var status: String                     // Queued | Running | Finished | Failed
    public var progress: Double
    public var sourcePath: String
    public var errorMessage: String?
    init(_ j: JSONValue) {
        id = j["taskID"]?.stringValue ?? ""
        status = j["status"]?.stringValue ?? ""
        progress = (j["progress"]?.doubleValue ?? 0) / 100
        sourcePath = j["sourcePath"]?.stringValue ?? ""
        errorMessage = j["errorMessage"]?.stringValue
    }
}

public extension QBittorrentClient {
    private func json(_ p: String, method m: HTTPMethod = .get, query: [(String, String)] = [], form: [(String, String)]? = nil) async throws -> JSONValue {
        let d = try await call(m, p, query: query, form: form)
        if d.isEmpty { return .null }
        return try HTTPClient.decode(JSONValue.self, from: d, path: p)
    }

    // MARK: RSS

    func rssItems() async throws -> [QBRSSNode] { QBRSSNode.tree(try await json("rss/items", query: [("withData", "true")])) }
    func rssAddFeed(url: String, path: String) async throws { try await call("rss/addFeed", form: [("url", url), ("path", path)]) }
    func rssAddFolder(path: String) async throws { try await call("rss/addFolder", form: [("path", path)]) }
    func rssRemove(path: String) async throws { try await call("rss/removeItem", form: [("path", path)]) }
    func rssMove(from: String, to: String) async throws { try await call("rss/moveItem", form: [("itemPath", from), ("destPath", to)]) }
    func rssRefresh(path: String) async throws { try await call("rss/refreshItem", form: [("itemPath", path)]) }
    func rssMarkRead(path: String, articleID: String? = nil) async throws {
        var f = [("itemPath", path)]
        if let articleID { f.append(("articleId", articleID)) }
        try await call("rss/markAsRead", form: f)
    }
    func rssSetFeedURL(path: String, url: String) async throws { try await call("rss/setFeedURL", form: [("path", path), ("url", url)]) }

    func rssRules() async throws -> [QBRSSRule] {
        (try await json("rss/rules").objectValue ?? [:]).map { QBRSSRule(name: $0.key, raw: $0.value) }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }
    func rssSetRule(_ r: QBRSSRule) async throws {
        let def = String(decoding: try JSONCoding.encoder.encode(r.raw), as: UTF8.self)
        try await call("rss/setRule", form: [("ruleName", r.name), ("ruleDef", def)])
    }
    func rssRenameRule(_ old: String, to new: String) async throws { try await call("rss/renameRule", form: [("ruleName", old), ("newRuleName", new)]) }
    func rssRemoveRule(_ name: String) async throws { try await call("rss/removeRule", form: [("ruleName", name)]) }
    /// Articles matching a rule, grouped by feed name.
    func rssMatching(rule: String) async throws -> [String: [String]] {
        (try await json("rss/matchingArticles", query: [("ruleName", rule)]).objectValue ?? [:])
            .mapValues { $0.arrayValue?.compactMap(\.stringValue) ?? [] }
    }

    // MARK: Search

    func searchPlugins() async throws -> [QBSearchPlugin] { (try await json("search/plugins").arrayValue ?? []).map(QBSearchPlugin.init) }
    func searchStart(_ pattern: String, plugins: [String] = ["enabled"], category: String = "all") async throws -> Int {
        let r = try await json("search/start", method: .post, form: [("pattern", pattern), ("plugins", plugins.joined(separator: "|")), ("category", category)])
        guard let id = r["id"]?.intValue else { throw APIError.decoding("search/start") }
        return id
    }
    func searchResults(_ id: Int, offset: Int = 0, limit: Int = 500) async throws -> QBSearchPage {
        let r = try await json("search/results", query: [("id", "\(id)"), ("offset", "\(offset)"), ("limit", "\(limit)")])
        return QBSearchPage(results: (r["results"]?.arrayValue ?? []).map(QBSearchResult.init),
                            running: r["status"]?.stringValue == "Running", total: r["total"]?.intValue ?? 0)
    }
    func searchStop(_ id: Int) async throws { try await call("search/stop", form: [("id", "\(id)")]) }
    func searchDelete(_ id: Int) async throws { try await call("search/delete", form: [("id", "\(id)")]) }
    func installSearchPlugins(_ sources: [String]) async throws { try await call("search/installPlugin", form: [("sources", sources.joined(separator: "|"))]) }
    func uninstallSearchPlugins(_ names: [String]) async throws { try await call("search/uninstallPlugin", form: [("names", names.joined(separator: "|"))]) }
    func enableSearchPlugins(_ names: [String], _ enable: Bool) async throws {
        try await call("search/enablePlugin", form: [("names", names.joined(separator: "|")), ("enable", enable ? "true" : "false")])
    }
    func updateSearchPlugins() async throws { try await call("search/updatePlugins") }

    // MARK: Pieces

    /// 0 = not downloaded, 1 = downloading, 2 = downloaded.
    func pieceStates(_ hash: String) async throws -> [UInt8] {
        (try await json("torrents/pieceStates", query: [("hash", hash)]).arrayValue ?? []).map { UInt8($0.intValue ?? 0) }
    }

    // MARK: Torrent creator (qBittorrent ≥ 5.0)

    func createTorrent(_ c: QBTorrentCreation) async throws -> String {
        var f: [(String, String)] = [("sourcePath", c.sourcePath), ("format", c.format), ("private", c.isPrivate ? "true" : "false"),
                                     ("startSeeding", c.startSeeding ? "true" : "false"), ("trackers", c.trackers.joined(separator: "|")),
                                     ("urlSeeds", c.urlSeeds.joined(separator: "|")), ("comment", c.comment), ("source", c.source)]
        if c.pieceSize > 0 { f.append(("pieceSize", "\(c.pieceSize)")) }
        if let p = c.torrentFilePath { f.append(("torrentFilePath", p)) }
        let r = try await json("torrentcreator/addTask", method: .post, form: f)
        guard let id = r["taskID"]?.stringValue else { throw APIError.decoding("torrentcreator/addTask") }
        return id
    }
    func creatorTasks(_ id: String? = nil) async throws -> [QBCreatorTask] {
        (try await json("torrentcreator/status", query: id.map { [("taskID", $0)] } ?? []).arrayValue ?? []).map(QBCreatorTask.init)
    }
    func createdTorrentFile(_ id: String) async throws -> Data { try await call(.get, "torrentcreator/torrentFile", query: [("taskID", id)]) }
    func deleteCreatorTask(_ id: String) async throws { try await call("torrentcreator/deleteTask", form: [("taskID", id)]) }
}
