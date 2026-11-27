import SwiftUI
import PilothouseKit
import PilothouseUI

/// Which *arr instance an action talks to.
enum ArrTarget {
    case radarr(RadarrStore)
    case sonarr(SonarrStore)

    var client: ArrClient {
        switch self {
        case .radarr(let s): s.client
        case .sonarr(let s): s.client
        }
    }
    var kind: ServiceKind { if case .radarr = self { .radarr } else { .sonarr } }
    var isMovies: Bool { kind == .radarr }
    var name: String {
        switch self {
        case .radarr(let s): s.name
        case .sonarr(let s): s.name
        }
    }
}

/// Editable state of one candidate file.
struct ManualImportDraft: Identifiable {
    var item: ArrManualImportItem
    var selected: Bool
    var movieId: Int?
    var seriesId: Int?
    var seasonNumber: Int?
    var episodeIds: [Int]
    var quality: ArrQuality?
    var languages: [ArrLanguage]
    var releaseGroup: String
    var id: String { item.id }

    init(_ item: ArrManualImportItem) {
        self.item = item
        movieId = item.movie?.id
        seriesId = item.series?.id
        episodeIds = item.episodes?.map(\.id) ?? []
        seasonNumber = item.seasonNumber ?? item.episodes?.first?.seasonNumber
        quality = item.quality
        languages = item.languages ?? []
        releaseGroup = item.releaseGroup ?? ""
        selected = false
        selected = !item.isRejected && (movieId != nil || (seriesId != nil && !episodeIds.isEmpty))
    }

    func isReady(movies: Bool) -> Bool {
        guard quality?.quality?.id != nil else { return false }
        return movies ? movieId != nil : (seriesId != nil && !episodeIds.isEmpty)
    }

    func file(movies: Bool, downloadId: String?) -> ArrManualImportFile {
        var releaseType: String?
        if !movies {
            let t = item.releaseType ?? "unknown"
            releaseType = t != "unknown" ? t : (episodeIds.count > 1 ? "multiEpisode" : "singleEpisode")
        }
        return ArrManualImportFile(
            path: item.path, folderName: item.folderName,
            movieId: movies ? movieId : nil,
            seriesId: movies ? nil : seriesId, seasonNumber: movies ? nil : seasonNumber, episodeIds: movies ? nil : episodeIds,
            quality: quality, languages: languages, releaseGroup: releaseGroup.nilIfEmpty,
            downloadId: item.downloadId ?? downloadId, indexerFlags: item.indexerFlags ?? 0, releaseType: releaseType)
    }
}

/// ARR-1: review the files of a download (or any server folder), fix their match, quality and language, then import.
struct ManualImportSheet: View {
    let target: ArrTarget
    var initialFolder = ""
    var downloadId: String?
    var subtitle: String?
    var done: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var folder = ""
    @State private var drafts: [ManualImportDraft] = []
    @State private var state: LoadState = .idle
    @State private var mode = ArrImportMode.move
    @State private var qualities: [ArrQualityDefinition] = []
    @State private var languages: [ArrLanguage] = []
    @State private var episodes: [Int: [SonarrEpisode]] = [:]

    private var selectedCount: Int { drafts.filter(\.selected).count }
    private var readyFiles: [ArrManualImportFile] {
        drafts.filter { $0.selected && $0.isReady(movies: target.isMovies) }.map { $0.file(movies: target.isMovies, downloadId: downloadId) }
    }
    private var unmatchedSelected: Int { drafts.filter { $0.selected && !$0.isReady(movies: target.isMovies) }.count }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(minWidth: 860, idealWidth: 960, minHeight: 520, idealHeight: 660)
        .task {
            folder = initialFolder
            if downloadId != nil { mode = .copy }
            if downloadId != nil || !folder.isEmpty { await scan() }
            async let q = try? target.client.qualityDefinitions()
            async let l = try? target.client.languages()
            let (qs, ls) = await (q, l)
            qualities = (qs ?? []).sorted { ($0.weight ?? 0) > ($1.weight ?? 0) }
            languages = (ls ?? []).filter { ($0.id ?? 0) >= 0 }.sorted { ($0.name ?? "") < ($1.name ?? "") }
            switch target {
            case .radarr(let s): await s.load()
            case .sonarr(let s): await s.load()
            }
        }
    }

    // MARK: Header / footer

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                Image(systemName: "square.and.arrow.down.on.square")
                    .font(.title2).foregroundStyle(target.kind.tint)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.tint(target.kind.tint.opacity(0.15)), in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Manual Import").font(.title2.bold())
                    Text(subtitle ?? "Import files into \(target.name)").foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Picker("Mode", selection: $mode) {
                    ForEach(ArrImportMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("Move removes the files from the download folder; Copy (or hardlink) keeps torrents seeding.")
            }
            if downloadId == nil {
                HStack {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    TextField("Folder path as seen by \(target.name), e.g. /downloads/complete/Movie.2024.1080p", text: $folder)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await scan() } }
                    Button { Task { await scan() } } label: { Label("Scan", systemImage: "magnifyingglass") }
                        .buttonStyle(.glassProminent)
                        .disabled(folder.trimmingCharacters(in: .whitespaces).isEmpty || state.isLoading)
                }
            }
        }
        .padding(20)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if !drafts.isEmpty {
                Toggle("Select all", isOn: Binding(
                    get: { drafts.allSatisfy(\.selected) },
                    set: { v in for i in drafts.indices { drafts[i].selected = v } }
                ))
                .toggleStyle(.checkbox)
                Text("\(selectedCount) of \(drafts.count) selected").foregroundStyle(.secondary)
                if unmatchedSelected > 0 {
                    Label("\(unmatchedSelected) need a \(target.isMovies ? "movie" : "series & episode") and quality", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout)
                }
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button {
                importSelected()
            } label: {
                Label(readyFiles.count == 1 ? "Import 1 File" : "Import \(readyFiles.count) Files", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(readyFiles.isEmpty || unmatchedSelected > 0)
        }
        .padding(16)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let e = state.error {
            ErrorView(message: e) { Task { await scan() } }
        } else if state.isLoading {
            LoadingView(label: "Scanning files…")
        } else if state == .idle {
            ContentUnavailableView("Choose a Folder", systemImage: "folder.badge.questionmark",
                                   description: Text("Enter a path on the \(target.kind.displayName) server, then Scan to list the files it can import."))
        } else if drafts.isEmpty {
            ContentUnavailableView("No Importable Files", systemImage: "doc.questionmark",
                                   description: Text("\(target.name) found no video files that aren't already in the library."))
        } else {
            List {
                ForEach($drafts) { $draft in
                    ManualImportRow(draft: $draft, target: target, qualities: qualities, languages: languages,
                                    episodes: draft.seriesId.flatMap { episodes[$0] }) { seriesId in
                        await loadEpisodes(seriesId)
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    // MARK: Actions

    private func scan() async {
        state = .loading
        do {
            let items = try await target.client.manualImportCandidates(
                folder: downloadId == nil ? folder.trimmingCharacters(in: .whitespaces) : nil,
                downloadId: downloadId, filterExistingFiles: true)
            drafts = items.map(ManualImportDraft.init)
            for id in Set(drafts.compactMap(\.seriesId)) { await loadEpisodes(id) }
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func loadEpisodes(_ seriesId: Int) async {
        guard episodes[seriesId] == nil, case .sonarr(let s) = target else { return }
        if let list = try? await s.client.episodes(seriesId: seriesId) { episodes[seriesId] = list }
    }

    private func importSelected() {
        let files = readyFiles
        let mode = mode
        let client = target.client
        let done = done
        app.run(files.count == 1 ? "Import started" : "Importing \(files.count) files") {
            try await client.manualImport(files: files, mode: mode)
            done()
        }
        dismiss()
    }
}

// MARK: - Row

private struct ManualImportRow: View {
    @Binding var draft: ManualImportDraft
    let target: ArrTarget
    let qualities: [ArrQualityDefinition]
    let languages: [ArrLanguage]
    let episodes: [SonarrEpisode]?
    var loadEpisodes: (Int) async -> Void

    @State private var pickingMedia = false
    @State private var pickingEpisodes = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("Import", isOn: $draft.selected).toggleStyle(.checkbox).labelsHidden().padding(.top, 2)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(draft.item.fileName).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        .help(draft.item.path)
                    Spacer()
                    Text(Fmt.bytes(draft.item.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    mediaButton
                    if !target.isMovies { episodeButton }
                    qualityMenu
                    languageMenu
                    TextField("Release group", text: $draft.releaseGroup)
                        .textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 130)
                }
                if let rejections = draft.item.rejections, !rejections.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(rejections, id: \.self) { r in
                            Label(r.text, systemImage: r.isPermanent ? "xmark.octagon.fill" : "clock.badge.exclamationmark.fill")
                                .foregroundStyle(r.isPermanent ? .red : .orange)
                        }
                    }
                    .font(.caption)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(draft.item.isRejected ? Color.red.opacity(0.05) : .clear, in: .rect(cornerRadius: 10))
        .opacity(draft.selected ? 1 : 0.8)
    }

    // Movie / series

    private var mediaLabel: String? {
        switch target {
        case .radarr(let s):
            guard let id = draft.movieId else { return nil }
            let m = s.movie(id: id) ?? draft.item.movie
            return m.map { "\($0.title)" + ($0.year.map { " (\(String($0)))" } ?? "") } ?? "Movie #\(id)"
        case .sonarr(let s):
            guard let id = draft.seriesId else { return nil }
            return (s.series(id: id) ?? draft.item.series)?.title ?? "Series #\(id)"
        }
    }

    private var mediaButton: some View {
        Button { pickingMedia = true } label: {
            Label(mediaLabel ?? (target.isMovies ? "Choose Movie…" : "Choose Series…"), systemImage: target.isMovies ? "film" : "tv")
                .lineLimit(1)
                .frame(maxWidth: 220, alignment: .leading)
        }
        .controlSize(.small)
        .buttonStyle(.glass)
        .tint(mediaLabel == nil ? .orange : nil)
        .popover(isPresented: $pickingMedia, arrowEdge: .bottom) {
            MediaPickerPopover(choices: choices) { choice in
                pickingMedia = false
                if target.isMovies {
                    draft.movieId = choice.id
                } else if draft.seriesId != choice.id {
                    draft.seriesId = choice.id
                    draft.episodeIds = []
                    draft.seasonNumber = nil
                    Task { await loadEpisodes(choice.id) }
                }
                draft.selected = draft.isReady(movies: target.isMovies) || draft.selected
            }
        }
    }

    private var choices: [MediaChoice] {
        switch target {
        case .radarr(let s): s.movies.compactMap { m in m.id.map { MediaChoice(id: $0, title: m.title, year: m.year) } }
        case .sonarr(let s): s.series.compactMap { m in m.id.map { MediaChoice(id: $0, title: m.title, year: m.year) } }
        }
    }

    // Episodes

    private var episodeLabel: String {
        guard !draft.episodeIds.isEmpty else { return "Episodes…" }
        let known = (episodes ?? draft.item.episodes ?? []).filter { draft.episodeIds.contains($0.id) }.sorted { $0.code < $1.code }
        if known.isEmpty { return "\(draft.episodeIds.count) episode(s)" }
        return known.count <= 2 ? known.map(\.code).joined(separator: ", ") : "\(known[0].code) +\(known.count - 1)"
    }

    private var episodeButton: some View {
        Button { pickingEpisodes = true } label: {
            Label(episodeLabel, systemImage: "list.number").lineLimit(1)
        }
        .controlSize(.small)
        .buttonStyle(.glass)
        .tint(draft.episodeIds.isEmpty ? .orange : nil)
        .disabled(draft.seriesId == nil)
        .popover(isPresented: $pickingEpisodes, arrowEdge: .bottom) {
            EpisodePickerPopover(episodes: episodes ?? draft.item.episodes ?? [], selection: Binding(
                get: { Set(draft.episodeIds) },
                set: { ids in
                    draft.episodeIds = ids.sorted()
                    draft.seasonNumber = (episodes ?? []).first { ids.contains($0.id) }?.seasonNumber ?? draft.seasonNumber
                    if draft.isReady(movies: false) { draft.selected = true }
                }
            ))
        }
    }

    // Quality / language

    private var qualityMenu: some View {
        Menu {
            ForEach(qualities) { def in
                Button(def.title ?? def.quality.name ?? "—") {
                    draft.quality = ArrQuality(quality: def.quality, revision: draft.quality?.revision ?? .init())
                }
            }
        } label: {
            Label(draft.quality?.quality?.name ?? "Quality", systemImage: "sparkles.tv")
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .controlSize(.small)
        .tint(draft.quality?.quality?.id == nil ? .orange : nil)
        .fixedSize()
    }

    private var languageMenu: some View {
        Menu {
            ForEach(languages, id: \.self) { lang in
                Toggle(lang.name ?? "—", isOn: Binding(
                    get: { draft.languages.contains { $0.id == lang.id } },
                    set: { on in
                        if on { draft.languages.append(lang) } else { draft.languages.removeAll { $0.id == lang.id } }
                    }
                ))
            }
        } label: {
            Label(draft.languages.isEmpty ? "Language" : draft.languages.compactMap(\.name).joined(separator: ", "), systemImage: "globe")
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .controlSize(.small)
        .frame(maxWidth: 170)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Pickers

struct MediaChoice: Identifiable, Hashable {
    let id: Int
    let title: String
    let year: Int?
}

/// Searchable list of library titles.
struct MediaPickerPopover: View {
    let choices: [MediaChoice]
    var pick: (MediaChoice) -> Void
    @State private var query = ""

    private var filtered: [MediaChoice] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let list = q.isEmpty ? choices : choices.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.year.map(String.init) == q }
        return Array(list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.prefix(200))
    }

    var body: some View {
        VStack(spacing: 8) {
            TextField("Search library", text: $query).textFieldStyle(.roundedBorder)
            List(filtered) { c in
                Button { pick(c) } label: {
                    HStack {
                        Text(c.title).lineLimit(1)
                        Spacer()
                        if let y = c.year, y > 0 { Text(String(y)).foregroundStyle(.secondary).monospacedDigit() }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
            .overlay { if choices.isEmpty { ProgressView() } }
        }
        .padding(12)
        .frame(width: 340, height: 380)
    }
}

/// Multi-select of a series' episodes, grouped by season.
struct EpisodePickerPopover: View {
    let episodes: [SonarrEpisode]
    @Binding var selection: Set<Int>

    private var seasons: [(Int, [SonarrEpisode])] {
        Dictionary(grouping: episodes, by: \.seasonNumber)
            .map { ($0.key, $0.value.sorted { $0.episodeNumber < $1.episodeNumber }) }
            .sorted { $0.0 > $1.0 }
    }

    var body: some View {
        List {
            ForEach(seasons, id: \.0) { season, eps in
                SwiftUI.Section(season == 0 ? "Specials" : "Season \(season)") {
                    ForEach(eps) { e in
                        Toggle(isOn: Binding(
                            get: { selection.contains(e.id) },
                            set: { on in if on { selection.insert(e.id) } else { selection.remove(e.id) } }
                        )) {
                            HStack {
                                Text(e.code).monospacedDigit().foregroundStyle(.secondary)
                                Text(e.title ?? "").lineLimit(1)
                                Spacer()
                                if e.hasFile == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Already has a file") }
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
        }
        .overlay { if episodes.isEmpty { ProgressView() } }
        .frame(width: 380, height: 420)
    }
}

/// Toolbar entry point used by Movies / Series.
struct ManualImportToolbarButton: View {
    let target: ArrTarget
    @State private var show = false

    var body: some View {
        Button { show = true } label: { Label("Manual Import…", systemImage: "square.and.arrow.down.on.square") }
            .help("Import files from a folder on the \(target.kind.displayName) server")
            .sheet(isPresented: $show) { ManualImportSheet(target: target) }
    }
}

extension ArrQueueItem {
    /// The download finished but Radarr/Sonarr couldn't import it on its own.
    var needsManualImport: Bool {
        switch (trackedDownloadState ?? "").lowercased() {
        case "importblocked", "importfailed", "failedpending": true
        case "importpending": hasWarning
        default: false
        }
    }
}
