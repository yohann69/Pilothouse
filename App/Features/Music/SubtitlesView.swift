import SwiftUI
import PilothouseKit
import PilothouseUI

/// Manage → Subtitles (Bazarr): what's missing, one-click automatic search, manual provider search, history.
struct SubtitlesView: View {
    @Environment(AppModel.self) private var app
    @State private var tab = 0
    @State private var movies: [BazarrItem] = []
    @State private var episodes: [BazarrItem] = []
    @State private var history: [BazarrHistoryEntry] = []
    @State private var state: LoadState = .idle
    @State private var manual: BazarrItem?

    private var client: BazarrClient? { app.instances(.bazarr).first.map(BazarrClient.init) }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Wanted Movies (\(movies.count))").tag(0); Text("Wanted Episodes (\(episodes.count))").tag(1); Text("History").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().padding(Space.m)
            StateSwitch(state: state, isEmpty: state != .loaded, retry: { Task { await load() } }) {
                if tab == 2 {
                    List(history) { h in
                        HStack {
                            Image(systemName: "captions.bubble").foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(h.title).font(.body.weight(.medium))
                                Text([h.action, h.language, h.provider, h.score.map { "score \($0)" }].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if let d = h.date { Text(d).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                } else {
                    let list = tab == 0 ? movies : episodes
                    List(list) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.body.weight(.medium))
                                if let s = item.subtitle, !s.isEmpty { Text(s).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            ForEach(item.missing) { lang in
                                Button(lang.label) { searchAuto(item, lang) }
                                    .buttonStyle(.glass).controlSize(.small)
                                    .help("Let Bazarr find the best \(lang.name) subtitle")
                            }
                            Button("Manual…") { manual = item }.controlSize(.small)
                        }
                    }
                    .overlay { if list.isEmpty { ContentUnavailableView("Nothing Missing", systemImage: "captions.bubble", description: Text("Every wanted subtitle is there.")) } }
                }
            }
        }
        .navigationTitle("Subtitles")
        .toolbar {
            ToolbarItemGroup {
                Button { app.run("Searching every missing subtitle") { try await client?.searchAllWanted(tab == 1 ? .episode : .movie) } } label: {
                    Label("Search All", systemImage: "magnifyingglass")
                }
                Button { Task { await load() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }
        }
        .task { await load() }
        .sheet(item: $manual) { item in if let client { ManualSubtitleSearch(item: item, client: client) } }
    }

    private func searchAuto(_ item: BazarrItem, _ lang: BazarrLanguage) {
        app.run("Searching \(lang.name) for \(item.title)") { try await client?.searchMissing(item, language: lang); await load() }
    }

    private func load() async {
        guard let client else { return }
        if state != .loaded { state = .loading }
        do {
            async let m = client.wanted(.movie)
            async let e = client.wanted(.episode)
            async let h = client.history(.movie)
            async let he = client.history(.episode)
            let (mm, ee) = try await (m, e)
            movies = mm.items; episodes = ee.items
            history = ((try? await h) ?? []) + ((try? await he) ?? [])
            state = .loaded
        } catch { state = .failed(error.localizedDescription) }
    }
}

/// Every provider's offers for one movie or episode, best score first; click to download.
struct ManualSubtitleSearch: View {
    let item: BazarrItem
    let client: BazarrClient
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var results: [BazarrCandidate] = []
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Subtitles for \(item.title)").font(.title3.bold())
                    if let s = item.subtitle { Text(s).foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(Space.l)
            List(results) { c in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(c.language).font(.body.weight(.semibold))
                            if c.hearingImpaired { Pill(text: "SDH", color: .blue) }
                            if c.forced { Pill(text: "Forced", color: .purple) }
                            Text(c.provider).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(c.release.first ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        if !c.dontMatches.isEmpty { Text("Doesn't match: " + c.dontMatches.joined(separator: ", ")).font(.caption2).foregroundStyle(.orange) }
                    }
                    Spacer()
                    Text("\(c.score)%").font(.callout.monospacedDigit().weight(.bold)).foregroundStyle(c.score >= 80 ? .green : c.score >= 50 ? .orange : .red)
                    Button("Download") {
                        app.run("Subtitle downloaded") { try await client.download(c, for: item); dismiss() }
                    }
                    .buttonStyle(.glassProminent).controlSize(.small)
                }
            }
            .overlay {
                if loading { VStack(spacing: 8) { ProgressView(); Text("Asking every provider…").foregroundStyle(.secondary) } }
                else if results.isEmpty { ContentUnavailableView("No Subtitles Found", systemImage: "captions.bubble") }
            }
        }
        .frame(width: 720, height: 560)
        .task {
            results = (try? await client.candidates(for: item)) ?? []
            loading = false
        }
    }
}
