import SwiftUI
import PilothouseKit
import PilothouseUI

/// Builds media-server providers for a connection. Providers register here.
@MainActor
enum MediaServerFactory {
    static var makers: [ServiceKind: (ServiceConfig) -> any MediaServerProvider] = [:]
    static func make(_ config: ServiceConfig) -> (any MediaServerProvider)? { makers[config.kind]?(config) }
}

/// State of one media server: libraries, home hubs, cached for instant launch.
@MainActor
@Observable
final class MediaServerStore {
    let config: ServiceConfig
    let provider: any MediaServerProvider
    var name: String { config.name }
    var libraries: [MSLibrary] = []
    var hubs: [MSHub] = []
    var state: LoadState = .idle
    private var lastLoaded: Date?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private let cache: LocalStore?
    @ObservationIgnored private let graph: MediaGraph

    init(config: ServiceConfig, provider: any MediaServerProvider, cache: LocalStore?, graph: MediaGraph) {
        self.config = config
        self.provider = provider
        self.cache = cache
        self.graph = graph
        if let cached = cache?.load([MSLibrary].self, service: config.id, key: "libraries") { libraries = cached.value }
        if let cached = cache?.load([MSHub].self, service: config.id, key: "hubs") { hubs = cached.value }
        if !libraries.isEmpty { state = .loaded }
    }

    func load(force: Bool = false) async {
        if !force, let lastLoaded, Date().timeIntervalSince(lastLoaded) < 30, !libraries.isEmpty { return }
        if libraries.isEmpty { state = .loading }
        do {
            async let l = provider.libraries()
            async let h = provider.homeHubs()
            let (libs, hubs) = try await (l, h)
            withAnimation(Motion.smooth) {
                self.libraries = libs.filter { $0.type != .photos && $0.type != .other }
                self.hubs = hubs.filter { !$0.items.isEmpty }
            }
            state = .loaded
            lastLoaded = .now
            cache?.save(self.libraries, service: config.id, key: "libraries")
            cache?.save(self.hubs, service: config.id, key: "hubs")
            registerInGraph(hubs.flatMap(\.items))
        } catch {
            if libraries.isEmpty { state = .failed(error.localizedDescription) }
        }
    }

    /// Live updates: refresh hubs when the server reports library or playback changes.
    func startEvents() {
        guard eventsTask == nil else { return }
        let provider = self.provider
        eventsTask = Task { [weak self] in
            for await event in provider.events() {
                guard let self else { return }
                switch event {
                case .libraryUpdated, .itemAdded, .itemRemoved, .playbackProgress:
                    self.lastLoaded = nil
                    await self.load(force: true)
                default: break
                }
            }
        }
    }

    func stopEvents() { eventsTask?.cancel(); eventsTask = nil }

    func image(_ path: String?, width: Int, height: Int? = nil) -> URL? {
        provider.imageURL(path, width: width, height: height)
    }

    func poster(_ item: MSItem, width: Int = 400) -> [URL?] {
        if [.album, .artist, .track].contains(item.kind) { return cover(item, width: width) }
        let path = item.kind == .episode ? (item.grandparentThumb ?? item.thumb) : item.thumb
        return [image(path, width: width, height: Int(Double(width) * 1.5))]
    }

    /// Square artwork for music (album cover, artist photo; a song uses its album's).
    func cover(_ item: MSItem, width: Int = 400) -> [URL?] {
        [image(item.thumb ?? item.grandparentThumb, width: width, height: width)]
    }

    func backdrop(_ item: MSItem, width: Int = 1920) -> [URL?] {
        [image(item.art ?? item.grandparentArt, width: width, height: width * 9 / 16)]
    }

    func still(_ item: MSItem, width: Int = 560) -> [URL?] {
        [image(item.thumb ?? item.art, width: width, height: width * 9 / 16)]
    }

    func registerInGraph(_ items: [MSItem]) {
        let graph = self.graph
        let svc = config.id, kind = config.kind
        Task.detached {
            for i in items {
                guard let type = i.mediaType, !i.ids.isEmpty else { continue }
                await graph.register(type: type, title: i.title, year: i.year, ids: i.ids,
                                     ref: ServiceRef(service: svc, kind: kind, id: i.id, role: .library))
            }
        }
    }
}

/// A library of a specific media server, selectable in the sidebar.
struct LibraryRef: Hashable, Codable {
    let server: UUID
    let library: String
}
