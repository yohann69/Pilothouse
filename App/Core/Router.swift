import SwiftUI
import PilothouseKit
import PilothouseUI

/// The two halves of the app.
enum AppMode: String, CaseIterable, Identifiable, Codable {
    case library, manage
    var id: String { rawValue }
    var title: String { self == .library ? String(localized: "Library") : String(localized: "Manage") }
    var symbol: String { self == .library ? "play.rectangle.on.rectangle" : "slider.horizontal.3" }
}

/// Typed deep links: `pilothouse://…`
enum DeepLink: Equatable {
    case section(Section)
    case movie(tmdb: Int)
    case show(tvdb: Int)
    case discover(tmdb: Int, isMovie: Bool)
    case torrent(hash: String)
    case search(String)
    /// A title's page in Library mode (`pilothouse://title/<library item id>`).
    case title(String)

    static let scheme = "pilothouse"

    /// Parse `pilothouse://movie/tmdb/27205`, `pilothouse://show/tvdb/81189`,
    /// `pilothouse://discover/movie/27205`, `pilothouse://torrent/<hash>`,
    /// `pilothouse://section/calendar`, `pilothouse://search?q=dune`.
    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let host = url.host()?.lowercased() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch host {
        case "section":
            guard let name = parts.first, let s = Section(rawValue: name) else { return nil }
            self = .section(s)
        case "movie":
            guard parts.count == 2, parts[0] == "tmdb", let id = Int(parts[1]) else { return nil }
            self = .movie(tmdb: id)
        case "show":
            guard parts.count == 2, parts[0] == "tvdb", let id = Int(parts[1]) else { return nil }
            self = .show(tvdb: id)
        case "discover":
            guard parts.count == 2, let id = Int(parts[1]), ["movie", "tv"].contains(parts[0]) else { return nil }
            self = .discover(tmdb: id, isMovie: parts[0] == "movie")
        case "torrent":
            guard let h = parts.first, h.count >= 32 else { return nil }
            self = .torrent(hash: h.lowercased())
        case "title":
            guard let id = parts.first else { return nil }
            self = .title(id)
        case "search":
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? ""
            self = .search(q)
        default:
            return nil
        }
    }

    var url: URL {
        let path: String = switch self {
        case .section(let s): "section/\(s.rawValue)"
        case .movie(let id): "movie/tmdb/\(id)"
        case .show(let id): "show/tvdb/\(id)"
        case .discover(let id, let movie): "discover/\(movie ? "movie" : "tv")/\(id)"
        case .torrent(let h): "torrent/\(h)"
        case .title(let id): "title/\(id)"
        case .search(let q): "search?q=\(q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q)"
        }
        return URL(string: "\(Self.scheme)://\(path)")!
    }
}

extension AppModel {
    /// Navigate to a deep link. Unknown items fall back to discovery or a toast.
    func open(_ link: DeepLink) {
        switch link {
        case .title(let id):
            if let item = (CinemaCatalog.movies(self) + CinemaCatalog.shows(self)).first(where: { $0.id == id }) {
                if mode != .library { toggleMode() }
                pendingCinemaItem = item
            }
        case .section(let s):
            if mode != s.mode { toggleMode() }
            selection = s
        case .movie(let tmdb):
            Task {
                if let store = radarr {
                    await store.load()
                    if let m = store.movie(tmdbId: tmdb), let id = m.id {
                        selection = .movies
                        paths[.movies] = NavigationPath([MovieRoute(id: id)])
                        return
                    }
                }
                if seerr != nil { open(.discover(tmdb: tmdb, isMovie: true)) } else { flash("That movie isn't in your library.", .info) }
            }
        case .show(let tvdb):
            Task {
                if let store = sonarr {
                    await store.load()
                    if let s = store.series(tvdbId: tvdb), let id = s.id {
                        selection = .series
                        paths[.series] = NavigationPath([SeriesRoute(id: id)])
                        return
                    }
                }
                flash("That show isn't in your library.", .info)
            }
        case .discover(let tmdb, let isMovie):
            guard seerr != nil else { flash("Connect a request service to discover titles.", .info); return }
            selection = .discover
            paths[.discover] = NavigationPath([SeerrRoute(tmdbId: tmdb, isMovie: isMovie)])
        case .torrent(let hash):
            selection = .torrents
            focusedTorrent = hash
        case .search(let q):
            globalSearchText = q
            showCommandPalette = true
        }
    }
}
