import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PilothouseKit
import PilothouseUI

/// One movie or episode with its subtitles: existing ones (sync, delete), missing ones (one-click search),
/// and a menu for searching everything missing, a manual provider search and uploading a file.
struct BazarrItemRow: View {
    let item: BazarrItem
    let client: BazarrClient
    var manual: (BazarrItem) -> Void
    var upload: (BazarrItem) -> Void
    var changed: () async -> Void
    @Environment(AppModel.self) private var app
    @State private var deleting: BazarrLanguage?

    var body: some View {
        HStack(spacing: Space.xs) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.body.weight(.medium)).lineLimit(1)
                if let s = item.subtitle, !s.isEmpty { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: Space.s)
            ForEach(item.subtitles.filter { $0.path != nil }) { sub in
                Menu {
                    Button { app.run("Syncing \(sub.name) for \(item.title)") { try await client.sync(item, subtitle: sub) } } label: {
                        Label("Sync Timing", systemImage: "waveform.badge.magnifyingglass")
                    }
                    Divider()
                    Button(role: .destructive) { deleting = sub } label: { Label("Delete Subtitle…", systemImage: "trash") }
                } label: {
                    Label(sub.label, systemImage: "checkmark.circle.fill")
                }
                .menuStyle(.button).buttonStyle(.glass).controlSize(.small).tint(.green).fixedSize()
                .help(sub.path ?? sub.label)
            }
            ForEach(item.missing) { lang in
                Button { searchAuto(lang) } label: { Label(lang.label, systemImage: "magnifyingglass") }
                    .buttonStyle(.glass).controlSize(.small).tint(.orange)
                    .help("Let Bazarr find the best \(lang.name) subtitle")
            }
            Menu {
                Button("Search All Missing", systemImage: "magnifyingglass") { searchAllMissing() }.disabled(item.missing.isEmpty)
                Button("Manual Search…", systemImage: "list.bullet.rectangle") { manual(item) }
                Button("Upload Subtitle…", systemImage: "square.and.arrow.up") { upload(item) }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(.glass).controlSize(.small).fixedSize()
        }
        .confirmationDialog("Delete the \(deleting?.label ?? "") subtitle of \(item.title)?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                guard let sub = deleting else { return }
                app.run("Subtitle deleted") { try await client.delete(item, subtitle: sub); await changed() }
            }
        } message: { Text("The file is removed from disk.") }
    }

    private func searchAuto(_ lang: BazarrLanguage) {
        app.run("Searching \(lang.name) for \(item.title)") { try await client.searchMissing(item, language: lang); await changed() }
    }

    private func searchAllMissing() {
        let langs = item.missing
        app.run("Searching \(langs.count) missing subtitle(s) for \(item.title)") {
            for l in langs { try await client.searchMissing(item, language: l) }
            await changed()
        }
    }
}

/// Library tab: every movie, or every series with its episodes on demand, with subtitle status per title.
struct SubtitleLibraryList: View {
    let client: BazarrClient
    var manual: (BazarrItem) -> Void
    var upload: (BazarrItem) -> Void
    @State private var kind = BazarrItem.Kind.movie
    @State private var movies: [BazarrItem] = []
    @State private var series: [BazarrSeries] = []
    @State private var episodes: [Int: [BazarrItem]] = [:]
    @State private var expanded = Set<Int>()
    @State private var missingOnly = false
    @State private var query = ""
    @State private var state: LoadState = .idle

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.s) {
                Picker("", selection: $kind) { Text("Movies").tag(BazarrItem.Kind.movie); Text("Series").tag(BazarrItem.Kind.episode) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Toggle("Missing only", isOn: $missingOnly).toggleStyle(.checkbox)
                Spacer()
                TextField("Filter titles", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
            }
            .padding(.horizontal, Space.m).padding(.bottom, Space.xs)
            StateSwitch(state: state, isEmpty: state != .loaded, retry: { Task { await load() } }) {
                List {
                    if kind == .movie {
                        ForEach(filteredMovies) { m in BazarrItemRow(item: m, client: client, manual: manual, upload: upload) { await reloadMovie(m) } }
                    } else {
                        ForEach(filteredSeries) { s in
                            DisclosureGroup(isExpanded: Binding(get: { expanded.contains(s.id) }, set: { on in
                                if on { expanded.insert(s.id); Task { await loadEpisodes(s.id) } } else { expanded.remove(s.id) }
                            })) {
                                if let eps = episodes[s.id] {
                                    ForEach(eps.filter { !missingOnly || !$0.missing.isEmpty }) { e in
                                        BazarrItemRow(item: e, client: client, manual: manual, upload: upload) { await loadEpisodes(s.id) }
                                    }
                                } else {
                                    ProgressView().controlSize(.small)
                                }
                            } label: {
                                HStack {
                                    Text(s.title).font(.body.weight(.medium))
                                    if let y = s.year, !y.isEmpty { Text(y).foregroundStyle(.secondary) }
                                    Spacer()
                                    if s.episodeMissingCount > 0 {
                                        Pill(text: "\(s.episodeMissingCount) missing", color: .orange, symbol: "captions.bubble")
                                    } else {
                                        Pill(text: "Complete", color: .green, symbol: "checkmark")
                                    }
                                    Text("\(s.episodeFileCount) episodes").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .overlay {
                    if (kind == .movie ? filteredMovies.isEmpty : filteredSeries.isEmpty) {
                        ContentUnavailableView("Nothing Here", systemImage: "captions.bubble",
                                               description: Text(missingOnly ? "No title misses a wanted subtitle." : "Bazarr has no titles yet."))
                    }
                }
            }
        }
        .task { await load() }
    }

    private func matches(_ title: String) -> Bool { query.isEmpty || title.localizedCaseInsensitiveContains(query) }
    private var filteredMovies: [BazarrItem] { movies.filter { matches($0.title) && (!missingOnly || !$0.missing.isEmpty) } }
    private var filteredSeries: [BazarrSeries] { series.filter { matches($0.title) && (!missingOnly || $0.episodeMissingCount > 0) } }

    func load() async {
        if state != .loaded { state = .loading }
        do {
            async let m = client.movies()
            async let s = client.series()
            (movies, series) = try await (m, s)
            episodes = [:]
            for id in expanded { await loadEpisodes(id) }
            state = .loaded
        } catch { state = .failed(error.localizedDescription) }
    }

    private func loadEpisodes(_ seriesID: Int) async {
        if let eps = try? await client.episodes(seriesID: seriesID) { episodes[seriesID] = eps }
    }

    private func reloadMovie(_ m: BazarrItem) async {
        guard let fresh = try? await client.movie(radarrID: m.arrID), let i = movies.firstIndex(where: { $0.id == m.id }) else { return }
        movies[i] = fresh
    }
}

/// Pick a subtitle file and tell Bazarr which language it is.
struct SubtitleUploadSheet: View {
    let item: BazarrItem
    let client: BazarrClient
    var done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var languages: [BazarrLanguageChoice] = []
    @State private var language = ""
    @State private var forced = false
    @State private var hearingImpaired = false
    @State private var file: URL?
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Upload Subtitle").font(.caption).foregroundStyle(.secondary)
                Text(item.title).font(.title3.bold())
                if let s = item.subtitle, !s.isEmpty { Text(s).foregroundStyle(.secondary) }
            }
            .padding(Space.l)
            Form {
                LabeledContent("File") {
                    HStack {
                        Text(file?.lastPathComponent ?? "None").foregroundStyle(file == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { choose() }
                    }
                }
                Picker("Language", selection: $language) {
                    ForEach(languages) { Text($0.name).tag($0.code2) }
                }
                Toggle("Forced (foreign parts only)", isOn: $forced)
                Toggle("Hearing impaired (SDH)", isOn: $hearingImpaired)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button { send() } label: {
                    if sending { ProgressView().controlSize(.small) } else { Label("Upload", systemImage: "square.and.arrow.up") }
                }
                .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                .disabled(file == nil || language.isEmpty || sending)
            }
            .padding(Space.m)
        }
        .frame(width: 480, height: 380)
        .task {
            // Missing languages first (what the user most likely uploads), then every enabled language.
            let missing = item.missing.map { BazarrLanguageChoice(code2: $0.code2, name: $0.name) }
            let enabled = (try? await client.languages()) ?? []
            var seen = Set<String>()
            languages = (missing + enabled).filter { seen.insert($0.code2).inserted }
            if let first = item.missing.first {
                language = first.code2; forced = first.forced; hearingImpaired = first.hearingImpaired
            } else {
                language = languages.first?.code2 ?? ""
            }
            if file == nil { choose() }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ["srt", "ass", "ssa", "vtt", "sub", "smi", "sup"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose a subtitle file for \(item.title)"
        if panel.runModal() == .OK { file = panel.url }
    }

    private func send() {
        guard let file else { return }
        sending = true
        let (lang, f, hi) = (language, forced, hearingImpaired)
        Task {
            do {
                let data = try Data(contentsOf: file)
                try await client.upload(item, language: lang, forced: f, hearingImpaired: hi, filename: file.lastPathComponent, data: data)
                app.flash("Subtitle uploaded for \(item.title)")
                done()
                dismiss()
            } catch {
                app.flash(error.localizedDescription, .error)
            }
            sending = false
        }
    }
}

/// Providers tab: which providers Bazarr has throttled (and a reset), plus the blacklist.
struct SubtitleProvidersView: View {
    let client: BazarrClient
    @Environment(AppModel.self) private var app
    @State private var providers: [BazarrProvider] = []
    @State private var blacklist: [BazarrBlacklistEntry] = []
    @State private var state: LoadState = .idle

    var body: some View {
        StateSwitch(state: state, isEmpty: state != .loaded, retry: { Task { await load() } }) {
            List {
                SwiftUI.Section {
                    if providers.isEmpty {
                        Label("Every provider is available.", systemImage: "checkmark.seal").foregroundStyle(.secondary)
                    }
                    ForEach(providers) { p in
                        HStack {
                            Image(systemName: p.isThrottled ? "hourglass" : "checkmark.circle.fill").foregroundStyle(p.isThrottled ? .orange : .green)
                            Text(p.name).font(.body.weight(.medium))
                            Spacer()
                            if !p.status.isEmpty { Pill(text: p.status, color: p.isThrottled ? .orange : .green) }
                            if let r = p.retry, !r.isEmpty { Text("Retry \(r)").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                } header: {
                    HStack {
                        Text("Throttled Providers")
                        Spacer()
                        Button("Reset Throttling") {
                            app.run("Providers reset") { try await client.resetProviders(); await load() }
                        }
                        .buttonStyle(.glass).controlSize(.small).disabled(providers.isEmpty)
                    }
                }
                SwiftUI.Section("Blacklist (\(blacklist.count))") {
                    if blacklist.isEmpty {
                        Label("No blacklisted subtitles.", systemImage: "hand.raised.slash").foregroundStyle(.secondary)
                    }
                    ForEach(blacklist) { b in
                        HStack {
                            Image(systemName: b.kind == .movie ? "film" : "tv").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(b.title).font(.body.weight(.medium))
                                Text([b.subtitle, b.language, b.provider].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if let d = b.date { Text(d).font(.caption).foregroundStyle(.secondary) }
                            Button("Remove") {
                                app.run("Removed from the blacklist") { try await client.removeFromBlacklist(b); await load() }
                            }
                            .buttonStyle(.glass).controlSize(.small)
                            .help("Allow Bazarr to download this subtitle again")
                        }
                    }
                }
            }
        }
        .task { await load() }
    }

    func load() async {
        if state != .loaded { state = .loading }
        do {
            async let p = client.providers()
            async let m = client.blacklist(.movie)
            async let e = client.blacklist(.episode)
            providers = try await p
            blacklist = ((try? await m) ?? []) + ((try? await e) ?? [])
            state = .loaded
        } catch { state = .failed(error.localizedDescription) }
    }
}
