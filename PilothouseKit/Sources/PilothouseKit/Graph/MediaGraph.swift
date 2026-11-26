import Foundation

/// External identity of a title, shared by every service.
public struct ExternalIDs: Codable, Sendable, Hashable {
    public var tmdb: Int?
    public var tvdb: Int?
    public var imdb: String?
    public var musicBrainz: String?

    public init(tmdb: Int? = nil, tvdb: Int? = nil, imdb: String? = nil, musicBrainz: String? = nil) {
        self.tmdb = tmdb; self.tvdb = tvdb
        self.imdb = imdb?.isEmpty == true ? nil : imdb
        self.musicBrainz = musicBrainz?.isEmpty == true ? nil : musicBrainz
    }

    public var isEmpty: Bool { tmdb == nil && tvdb == nil && imdb == nil && musicBrainz == nil }

    /// Keys used to join entities (most specific first).
    var joinKeys: [String] {
        var k: [String] = []
        if let imdb { k.append("imdb:\(imdb.lowercased())") }
        if let tmdb { k.append("tmdb:\(tmdb)") }
        if let tvdb { k.append("tvdb:\(tvdb)") }
        if let musicBrainz { k.append("mb:\(musicBrainz.lowercased())") }
        return k
    }

    mutating func merge(_ o: ExternalIDs) {
        tmdb = tmdb ?? o.tmdb
        tvdb = tvdb ?? o.tvdb
        imdb = imdb ?? o.imdb
        musicBrainz = musicBrainz ?? o.musicBrainz
    }

    /// Parse provider GUIDs like `tmdb://27205`, `imdb://tt1375666`, `com.plexapp.agents.imdb://tt…?lang=en`,
    /// or Jellyfin/Emby ProviderIds dictionaries.
    public static func parse(guids: [String] = [], providerIDs: [String: String] = [:]) -> ExternalIDs {
        var ids = ExternalIDs()
        for g in guids {
            let lower = g.lowercased()
            guard let sep = lower.range(of: "://") else { continue }
            let scheme = String(lower[..<sep.lowerBound])
            var value = String(g[sep.upperBound...])
            if let q = value.firstIndex(of: "?") { value = String(value[..<q]) }
            if scheme.hasSuffix("imdb") { ids.imdb = ids.imdb ?? value }
            else if scheme.hasSuffix("tmdb") || scheme.hasSuffix("themoviedb") { ids.tmdb = ids.tmdb ?? Int(value) }
            else if scheme.hasSuffix("tvdb") || scheme.hasSuffix("thetvdb") { ids.tvdb = ids.tvdb ?? Int(value.split(separator: "/").first.map(String.init) ?? value) }
            else if scheme.contains("musicbrainz") || scheme == "mbid" { ids.musicBrainz = ids.musicBrainz ?? value }
        }
        for (k, v) in providerIDs {
            switch k.lowercased() {
            case "imdb": ids.imdb = ids.imdb ?? v
            case "tmdb": ids.tmdb = ids.tmdb ?? Int(v)
            case "tvdb": ids.tvdb = ids.tvdb ?? Int(v)
            case "musicbrainzalbum", "musicbrainzreleasegroup", "musicbrainzartist": ids.musicBrainz = ids.musicBrainz ?? v
            default: break
            }
        }
        return ids
    }
}

public enum MediaType: String, Codable, Sendable, Hashable {
    case movie, show, season, episode, artist, album, track, book
}

/// A reference to an object inside one service instance.
public struct ServiceRef: Codable, Sendable, Hashable {
    public var service: UUID       // ServiceConfig.id
    public var kind: ServiceKind
    public var id: String          // ratingKey, movieId, seriesId, infoHash, nzo_id, mediaId…
    public var role: Role

    public enum Role: String, Codable, Sendable, Hashable {
        case library      // media server item
        case managed      // *arr item
        case file         // *arr file
        case request      // request service
        case download     // download client item
        case subtitles    // Bazarr item
        case maintenance  // Maintainerr collection membership
    }

    public init(service: UUID, kind: ServiceKind, id: String, role: Role) {
        self.service = service; self.kind = kind; self.id = id; self.role = role
    }
}

/// One title across the whole stack.
public struct MediaEntity: Sendable, Hashable, Identifiable {
    public let id: UUID
    public var type: MediaType
    public var title: String
    public var year: Int?
    public var ids: ExternalIDs
    public var refs: Set<ServiceRef>

    public func refs(_ role: ServiceRef.Role) -> [ServiceRef] { refs.filter { $0.role == role } }
    public func ref(_ kind: ServiceKind, role: ServiceRef.Role? = nil) -> ServiceRef? {
        refs.first { $0.kind == kind && (role == nil || $0.role == role) }
    }
}

/// Cross-service identity index. Thread-safe; updated incrementally as providers report items.
public actor MediaGraph {
    private var entities: [UUID: MediaEntity] = [:]
    private var byKey: [String: UUID] = [:]
    private var byRef: [ServiceRef: UUID] = [:]
    private var byDownload: [String: UUID] = [:]   // lowercase hash / nzo id

    public init() {}

    public var count: Int { entities.count }

    /// Register (or enrich) an entity seen in a service. Returns the entity id.
    @discardableResult
    public func register(type: MediaType, title: String, year: Int? = nil, ids: ExternalIDs, ref: ServiceRef) -> UUID {
        // 1. Known by this exact ref?
        if let existing = byRef[ref] { return enrich(existing, ids: ids, title: title, year: year) }
        // 2. Known by an external id (same type family)?
        let keys = ids.joinKeys.map { "\(type.joinFamily):\($0)" }
        if let hit = keys.compactMap({ byKey[$0] }).first {
            entities[hit]?.refs.insert(ref)
            byRef[ref] = hit
            return enrich(hit, ids: ids, title: title, year: year)
        }
        // 3. New entity
        let id = UUID()
        entities[id] = MediaEntity(id: id, type: type, title: title, year: year, ids: ids, refs: [ref])
        byRef[ref] = id
        for k in keys { byKey[k] = id }
        return id
    }

    private func enrich(_ id: UUID, ids: ExternalIDs, title: String, year: Int?) -> UUID {
        guard var e = entities[id] else { return id }
        e.ids.merge(ids)
        if e.year == nil { e.year = year }
        if e.title.isEmpty { e.title = title }
        entities[id] = e
        for k in e.ids.joinKeys { byKey["\(e.type.joinFamily):\(k)"] = id }
        return id
    }

    /// Link a download (torrent hash / usenet id) to an entity found through an *arr queue or history record.
    public func linkDownload(_ downloadID: String, client: ServiceRef?, to entity: UUID) {
        let key = downloadID.lowercased()
        byDownload[key] = entity
        if let client { entities[entity]?.refs.insert(client); byRef[client] = entity }
    }

    public func remove(ref: ServiceRef) {
        guard let id = byRef.removeValue(forKey: ref) else { return }
        entities[id]?.refs.remove(ref)
        if entities[id]?.refs.isEmpty == true {
            if let e = entities.removeValue(forKey: id) {
                for k in e.ids.joinKeys { byKey.removeValue(forKey: "\(e.type.joinFamily):\(k)") }
            }
        }
    }

    public func entity(_ id: UUID) -> MediaEntity? { entities[id] }
    public func entity(for ref: ServiceRef) -> MediaEntity? { byRef[ref].flatMap { entities[$0] } }
    public func entity(type: MediaType, ids: ExternalIDs) -> MediaEntity? {
        ids.joinKeys.lazy.compactMap { self.byKey["\(type.joinFamily):\($0)"] }.first.flatMap { entities[$0] }
    }
    public func entity(downloadID: String) -> MediaEntity? { byDownload[downloadID.lowercased()].flatMap { entities[$0] } }
    public func all() -> [MediaEntity] { Array(entities.values) }
}

extension MediaType {
    /// Movies only join movies, shows only join shows, etc.
    var joinFamily: String {
        switch self {
        case .movie: "movie"
        case .show, .season: "show"
        case .episode: "episode"
        case .artist: "artist"
        case .album, .track: "album"
        case .book: "book"
        }
    }
}
