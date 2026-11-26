import Foundation
import PilothouseKit

/// Derives the `empty` dataset from a recorded one: the same endpoints and JSON shapes, but a freshly
/// installed stack with no media, torrents, requests, history or indexers. Configuration endpoints
/// (status, quality profiles, root folders, disk space, preferences…) are kept so connection tests pass.
public enum EmptyDataset {
    /// Paths answered verbatim (suffix match).
    static let keep = [
        "/system/status", "/qualityprofile", "/rootfolder", "/diskspace", "/system/task", "/app/version", "/app/webapiVersion",
        "/app/preferences", "/app/defaultSavePath", "/transfer/speedLimitsMode", "/auth/me", "/api/v1/status",
        "/service/radarr", "/service/sonarr", "/downloadclient", "/applications"
    ]

    public static func make(from routes: [(Route, Data)], kind: FixtureKind) -> [(Route, Data)] {
        routes.compactMap { route, data in
            // Per-item pages make no sense without items.
            if route.path.range(of: #"/\d+$"#, options: .regularExpression) != nil, route.path.contains("/service/") == false { return nil }
            if route.path.contains("/torrents/") || route.path.hasSuffix("/sync/torrentPeers") { return nil }
            if route.query.contains("movieId=") || route.query.contains("seriesId=") { return nil }
            if keep.contains(where: { route.path.hasSuffix($0) }) && !route.path.hasSuffix("/rootfolder") { return (route, data) }
            guard route.contentType.contains("json"), let v = FixtureJSON.decode(data) else { return (route, data) }
            return (route, FixtureJSON.encode(empty(v, path: route.path)))
        }
    }

    static func empty(_ v: JSONValue, path: String) -> JSONValue {
        switch v {
        case .array(let a):
            if path.hasSuffix("/rootfolder") {
                return .array(a.map { var x = $0; x["unmappedFolders"] = []; x["freeSpace"] = x["freeSpace"] ?? 0; return x })
            }
            return []
        case .object(var o):
            for (k, x) in o {
                switch k {
                case "records", "results", "tags", "indexers", "userAgents", "hosts", "torrents_removed", "categories_removed", "tags_removed":
                    if x.arrayValue != nil { o[k] = [] }
                case "torrents", "trackers", "categories":
                    if x.objectValue != nil { o[k] = .object([:]) }
                case "totalRecords", "totalResults", "pages", "results_count",
                     "total", "movie", "tv", "pending", "approved", "declined", "processing", "available", "completed", "failed",
                     "count", "unknownCount", "errors", "warnings", "unknownErrors", "unknownWarnings":
                    if x.doubleValue != nil { o[k] = 0 }
                case "totalPages":
                    if x.doubleValue != nil { o[k] = 1 }
                case "pageInfo":
                    var p = x
                    if p["pages"] != nil { p["pages"] = 0 }
                    if p["results"] != nil { p["results"] = 0 }
                    o[k] = p
                case "server_state":
                    var s = x
                    for key in ["dl_info_speed", "up_info_speed", "dl_info_data", "up_info_data", "alltime_dl", "alltime_ul", "total_peer_connections", "dht_nodes"]
                    where s[key] != nil { s[key] = 0 }
                    o[k] = s
                default: break
                }
            }
            return .object(o)
        default:
            return v
        }
    }
}
