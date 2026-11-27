import SwiftUI
import PilothouseKit
import PilothouseUI

/// Manage → Music (Lidarr): artist wall, artist page with albums, album sheet with tracks and file quality.
struct MusicView: View {
    @Environment(AppModel.self) private var app
    @State private var artists: [LidarrArtist] = []
    @State private var state: LoadState = .idle
    @State private var search = ""
    @State private var selected: LidarrArtist?
    @State private var adding = false

    private var client: LidarrClient? { app.instances(.lidarr).first.map(LidarrClient.init) }
    private var rows: [LidarrArtist] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return artists.filter { q.isEmpty || $0.artistName.localizedCaseInsensitiveContains(q) }
            .sorted { $0.artistName.localizedStandardCompare($1.artistName) == .orderedAscending }
    }

    var body: some View {
        StateSwitch(state: state, isEmpty: artists.isEmpty && state != .loaded, retry: { Task { await load() } }) {
            if artists.isEmpty {
                ContentUnavailableView {
                    Label("No Artists", systemImage: "music.mic")
                } actions: { Button("Add Artist") { adding = true }.buttonStyle(.glassProminent) }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: Space.l, alignment: .top)], spacing: Space.xl) {
                        ForEach(rows, id: \.stableID) { a in
                            Button { selected = a } label: { ArtistTile(artist: a, client: client) }.buttonStyle(.plain)
                        }
                    }
                    .padding(Space.l)
                }
            }
        }
        .navigationTitle("Music")
        .navigationSubtitle("\(artists.count) artists")
        .searchable(text: $search, placement: .toolbar, prompt: "Filter artists")
        .toolbar {
            ToolbarItemGroup {
                Button { adding = true } label: { Label("Add Artist", systemImage: "plus") }
                Button { Task { await load() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }
        }
        .task { await load() }
        .sheet(item: $selected) { a in if let client { ArtistSheet(artist: a, client: client) } }
        .sheet(isPresented: $adding) { if let client { AddArtistSheet(client: client) { Task { await load() } } } }
    }

    private func load() async {
        guard let client else { return }
        if artists.isEmpty { state = .loading }
        do { artists = try await client.artists(); state = .loaded } catch { state = .failed(error.localizedDescription) }
    }
}

private struct ArtistTile: View {
    let artist: LidarrArtist
    let client: LidarrClient?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RemoteImage([client?.imageURL(artist.images?.image("poster") ?? artist.images?.image("fanart"), width: 400),
                         artist.remotePoster.flatMap(URL.init(string:))], pixelWidth: 400) { GeneratedArtwork(title: artist.artistName, symbol: "music.mic") }
                .aspectRatio(1, contentMode: .fill)
                .clipShape(.rect(cornerRadius: 12))
            Text(artist.artistName).font(.callout.weight(.semibold)).lineLimit(1)
            let s = artist.statistics
            Text("\(s?.albumCount ?? 0) albums · \(s?.trackFileCount ?? 0)/\(s?.totalTrackCount ?? 0) tracks")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct ArtistSheet: View {
    let artist: LidarrArtist
    let client: LidarrClient
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var albums: [LidarrAlbum] = []
    @State private var album: LidarrAlbum?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.m) {
                Text(artist.artistName).font(.title2.bold())
                if let t = artist.artistType { Pill(text: t, color: .secondary) }
                Spacer()
                if app.hasMusicLibrary {
                    Button { app.playFromServer(artist: artist.artistName) } label: { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(.glassProminent)
                    Button { app.playFromServer(artist: artist.artistName, shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }
                }
                Button("Search Missing") { if let id = artist.id { app.run("Searching \(artist.artistName)") { try await client.searchArtist(id) } } }
                Button("Refresh") { if let id = artist.id { app.run("Refreshing") { try await client.refreshArtist(id) } } }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(Space.l)
            if let o = artist.overview { Text(o).font(.callout).foregroundStyle(.secondary).lineLimit(3).padding(.horizontal, Space.l) }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 170), spacing: Space.m, alignment: .top)], spacing: Space.l) {
                    ForEach(albums, id: \.stableID) { a in
                        Button { album = a } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                RemoteImage([client.imageURL(a.images?.image("cover"), width: 300), a.remoteCover.flatMap(URL.init(string:))], pixelWidth: 300) {
                                    GeneratedArtwork(title: a.title, symbol: "opticaldisc")
                                }
                                .aspectRatio(1, contentMode: .fill).clipShape(.rect(cornerRadius: 8))
                                .opacity(a.monitored == false ? 0.5 : 1)
                                Text(a.title).font(.caption.weight(.semibold)).lineLimit(1)
                                HStack(spacing: 4) {
                                    Text([a.year.map(String.init), a.albumType].compactMap { $0 }.joined(separator: " · "))
                                    Spacer()
                                    let s = a.statistics
                                    Text("\(s?.trackFileCount ?? 0)/\(s?.totalTrackCount ?? s?.trackCount ?? 0)")
                                        .foregroundStyle((s?.percentOfTracks ?? 0) >= 100 ? .green : .secondary)
                                }
                                .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(a.monitored == true ? "Unmonitor" : "Monitor") {
                                if let id = a.id { app.run { try await client.setAlbumsMonitored([id], monitored: !(a.monitored ?? false)); await load() } }
                            }
                            Button("Search") { if let id = a.id { app.run("Searching \(a.title)") { try await client.searchAlbums([id]) } } }
                            if app.hasMusicLibrary, (a.statistics?.trackFileCount ?? 0) > 0 {
                                Divider()
                                Button("Play", systemImage: "play") { app.playFromServer(album: a.title, artist: artist.artistName) }
                                Button("Shuffle", systemImage: "shuffle") { app.playFromServer(album: a.title, artist: artist.artistName, shuffled: true) }
                            }
                        }
                    }
                }
                .padding(Space.l)
            }
        }
        .frame(width: 820, height: 640)
        .task { await load() }
        .sheet(item: Binding(get: { album.map { IDBox(album: $0) } }, set: { album = $0?.album })) { box in AlbumTracks(album: box.album, client: client) }
    }

    struct IDBox: Identifiable { let album: LidarrAlbum; var id: String { album.stableID } }

    private func load() async {
        guard let id = artist.id else { return }
        albums = ((try? await client.albums(artistID: id)) ?? []).sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
    }
}

private struct AlbumTracks: View {
    let album: LidarrAlbum
    let client: LidarrClient
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [LidarrTrack] = []
    @State private var files: [Int: LidarrTrackFile] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(album.title).font(.title3.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(Space.l)
            List(tracks) { t in
                HStack {
                    Text(t.trackNumber ?? "\(t.absoluteTrackNumber ?? 0)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 28, alignment: .trailing)
                    Text(t.title ?? "Track").lineLimit(1)
                    if t.explicit == true { Text("E").font(.caption2.bold()).padding(.horizontal, 4).background(.secondary.opacity(0.3), in: .rect(cornerRadius: 3)) }
                    Spacer()
                    if let f = t.trackFileId.flatMap({ files[$0] }) {
                        let mi = f.mediaInfo
                        Text([mi?.audioFormat, mi?.audioBits.map { "\($0)-bit" }, mi?.audioSampleRate, mi?.audioBitrate].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    } else if t.hasFile != true {
                        Text("Missing").font(.caption).foregroundStyle(.orange)
                    }
                    if let d = t.duration { Text(Duration.milliseconds(d).formatted(.time(pattern: .minuteSecond))).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
            }
        }
        .frame(width: 640, height: 520)
        .task {
            guard let id = album.id else { return }
            async let t = client.tracks(albumID: id)
            async let f = client.trackFiles(albumID: id)
            tracks = ((try? await t) ?? []).sorted { ($0.mediumNumber ?? 1, $0.absoluteTrackNumber ?? 0) < ($1.mediumNumber ?? 1, $1.absoluteTrackNumber ?? 0) }
            files = Dictionary(((try? await f) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }
}

private struct AddArtistSheet: View {
    let client: LidarrClient
    var added: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var term = ""
    @State private var results: [LidarrArtist] = []
    @State private var searching = false
    @State private var error: String?
    @State private var needsRoot = false
    @State private var rootPath = "/music"
    @State private var pending: LidarrArtist?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("", text: $term, prompt: Text("Search MusicBrainz for an artist")).textFieldStyle(.roundedBorder).onSubmit(search)
                Button("Search", action: search).buttonStyle(.glassProminent)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(Space.l)
            if needsRoot {
                HStack {
                    Image(systemName: "folder.badge.plus").foregroundStyle(.tint)
                    Text("Lidarr needs a folder for your music:")
                    TextField("", text: $rootPath).textFieldStyle(.roundedBorder).frame(width: 200)
                    Button("Create and Add") { createRootAndAdd() }.buttonStyle(.glassProminent)
                }
                .padding(.horizontal, Space.l).padding(.bottom, Space.s)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.l).padding(.bottom, Space.s)
            }
            List(results, id: \.stableID) { a in
                HStack {
                    VStack(alignment: .leading) {
                        Text(a.artistName).font(.body.weight(.medium))
                        Text([a.disambiguation, a.artistType].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Add") { add(a) }.buttonStyle(.glass)
                }
            }
            .overlay { if searching { ProgressView() } }
        }
        .frame(width: 560, height: 480)
    }

    private func search() {
        searching = true
        Task { results = (try? await client.lookupArtist(term)) ?? []; searching = false }
    }

    private func add(_ a: LidarrArtist) {
        error = nil
        Task {
            do {
                async let roots = client.rootFolders()
                async let q = client.qualityProfiles()
                async let m = client.metadataProfiles()
                let (r, qp, mp) = try await (roots, q, m)
                guard let qid = qp.first?.id, let mid = mp.first?.id else { error = "Lidarr has no quality or metadata profile yet."; return }
                guard let root = r.first?.path else { pending = a; withAnimation { needsRoot = true }; return }
                try await client.addArtist(a, rootFolder: root, qualityProfileID: qid, metadataProfileID: mid)
                app.flash("Added \(a.artistName)")
                added(); dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func createRootAndAdd() {
        error = nil
        Task {
            do {
                let qp = try await client.qualityProfiles(), mp = try await client.metadataProfiles()
                guard let qid = qp.first?.id, let mid = mp.first?.id else { return }
                try await client.addMusicRootFolder(path: rootPath, name: "Music", qualityProfileID: qid, metadataProfileID: mid)
                withAnimation { needsRoot = false }
                if let p = pending { add(p) }
            } catch { self.error = error.localizedDescription }
        }
    }
}

