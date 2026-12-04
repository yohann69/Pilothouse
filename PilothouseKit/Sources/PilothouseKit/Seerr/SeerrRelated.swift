import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A film series ("The Hunger Games Collection"): its films in release order.
public struct SeerrCollection: Sendable, Hashable {
    public var id: Int
    public var name: String
    public var parts: [SeerrMediaResult]
}

extension SeerrClient {
    /// TMDB "similar" titles: the fallback when there are no recommendations.
    public func similarTitles(tmdbId: Int, isMovie: Bool) async throws -> SeerrDiscoverPage {
        try await get(SeerrDiscoverPage.self, "\(isMovie ? "movie" : "tv")/\(tmdbId)/similar", [("page", "1")])
    }

    /// The collection a film belongs to, with every part (nil when it stands alone).
    public func collection(ofMovie tmdbId: Int) async throws -> SeerrCollection? {
        let details = try await detailsRaw(tmdbId: tmdbId, isMovie: true)
        guard let id = details["collection"]?["id"]?.intValue else { return nil }
        let j = try await get(JSONValue.self, "collection/\(id)")
        let parts = (j["parts"]?.arrayValue ?? []).compactMap { try? $0.decode(SeerrMediaResult.self) }
            .sorted { ($0.releaseDate ?? "9999") < ($1.releaseDate ?? "9999") }
        guard parts.count > 1 else { return nil }
        return SeerrCollection(id: id, name: j["name"]?.stringValue ?? details["collection"]?["name"]?.stringValue ?? "", parts: parts)
    }
}
