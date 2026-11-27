import SwiftUI
import PilothouseKit
import PilothouseUI

/// One moment in a title's life across the stack.
struct LifeEvent: Identifiable, Hashable {
    enum Kind { case requested, added, grabbed, imported, failed, watched, leaving }
    let id = UUID()
    let date: Date
    let kind: Kind
    let title: String
    let detail: String?

    var symbol: String {
        switch kind {
        case .requested: "hand.raised.fill"; case .added: "plus.circle.fill"; case .grabbed: "arrow.down.circle.fill"
        case .imported: "checkmark.circle.fill"; case .failed: "exclamationmark.triangle.fill"; case .watched: "eye.fill"; case .leaving: "hourglass"
        }
    }
    var color: Color {
        switch kind {
        case .requested: .purple; case .added: .blue; case .grabbed: .teal; case .imported: .green
        case .failed: .red; case .watched: Cinema.ember; case .leaving: Color(red: 1, green: 0.42, blue: 0.35)
        }
    }
}

/// Gathers a title's story from Seerr, Radarr/Sonarr, the media server and Maintainerr.
@MainActor
enum TitleLife {
    static func events(for item: CinemaItem, app: AppModel, index: MediaIndex) async -> (events: [LifeEvent], downloadIDs: [String], requestIDs: [Int], seerrMediaID: Int?) {
        var out: [LifeEvent] = []
        var downloads: [String] = []
        var requests: [Int] = []
        var mediaID: Int?
        if let seerr = app.seerr, let tmdb = item.tmdbID,
           let info = try? await seerr.client.details(tmdbId: tmdb, isMovie: item.kind == .movie).mediaInfo {
            mediaID = info.id
            for r in info.requests ?? [] {
                requests.append(r.id)
                if let d = r.createdAt {
                    out.append(LifeEvent(date: d, kind: .requested, title: "Requested by \(r.requestedBy?.name ?? "someone")",
                                         detail: (r.is4k ?? false) ? "4K request" : nil))
                }
            }
        }
        if let added = item.added { out.append(LifeEvent(date: added, kind: .added, title: "Added to your library", detail: nil)) }
        var records: [ArrHistoryRecord] = []
        switch item.source {
        case .radarr(let id): records = (try? await app.radarr?.client.history(movieId: id)) ?? []
        case .sonarr(let id): records = (try? await app.sonarr?.client.history(seriesId: id)) ?? []
        default: break
        }
        for r in records {
            let quality = r.quality?.quality?.name
            switch r.eventType {
            case "grabbed":
                if let d = r.downloadId { downloads.append(d) }
                let indexer = r.data?["indexer"] ?? nil
                out.append(LifeEvent(date: r.date, kind: .grabbed, title: "Found and sent to download",
                                     detail: [r.sourceTitle, indexer.map { "via \($0)" }].compactMap { $0 }.joined(separator: " · ")))
            case "downloadFolderImported", "episodeFileImported", "movieFileImported":
                out.append(LifeEvent(date: r.date, kind: .imported, title: r.episode.map { "Episode \($0.seasonNumber)×\($0.episodeNumber) ready" } ?? "Ready to watch",
                                     detail: quality))
            case "downloadFailed", "importFailed":
                out.append(LifeEvent(date: r.date, kind: .failed, title: "Download failed", detail: r.sourceTitle))
            default: break
            }
        }
        if let e = index.entry(for: item)?.item, let viewed = e.lastViewedAt {
            out.append(LifeEvent(date: viewed, kind: .watched, title: e.viewCount > 1 ? "Watched \(e.viewCount) times" : "Watched", detail: nil))
        }
        if let l = MaintainerrHub.shared.leaving(for: item), let d = l.media.deleteDate {
            out.append(LifeEvent(date: d, kind: .leaving, title: "Scheduled for cleanup", detail: "“\(l.collection.title)”"))
        }
        // Episodes make long stories: keep each kind's latest few, newest last.
        let trimmed = Dictionary(grouping: out, by: { "\($0.kind)" }).flatMap { _, v in v.sorted { $0.date > $1.date }.prefix(3) }
        return (trimmed.sorted { $0.date < $1.date }, Array(Set(downloads)), requests, mediaID)
    }
}

/// The title's story, as a timeline.
struct LifeTimeline: View {
    let events: [LifeEvent]
    @State private var shown = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(events.enumerated()), id: \.element.id) { i, e in
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 0) {
                        Image(systemName: e.symbol).font(.system(size: 15)).foregroundStyle(e.color)
                            .frame(width: 30, height: 30).background(e.color.opacity(0.15), in: .circle)
                        if i < events.count - 1 { Rectangle().fill(.white.opacity(0.12)).frame(width: 2).frame(maxHeight: .infinity) }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Cinema.paper)
                        if let d = e.detail, !d.isEmpty { Text(d).font(.system(size: 12)).foregroundStyle(Cinema.mist).lineLimit(2) }
                        Text(e.date > .now ? "on " + e.date.formatted(date: .abbreviated, time: .omitted) : e.date.formatted(.relative(presentation: .named)))
                            .font(.system(size: 11)).foregroundStyle(Cinema.faint)
                    }
                    .padding(.bottom, 18)
                }
                .opacity(shown ? 1 : 0)
                .offset(x: shown ? 0 : -16)
                .animation(Cinema.reveal.delay(Double(i) * 0.06), value: shown)
            }
        }
        .onAppear { shown = true }
    }
}

/// Removes a title from the whole stack in one confirmed step.
struct DeleteEverywhereSheet: View {
    let item: CinemaItem
    let downloadIDs: [String]
    let requestIDs: [Int]
    let seerrMediaID: Int?
    var done: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var files = true
    @State private var exclusion = false
    @State private var request = true
    @State private var torrents = true
    @State private var rescan = true
    @State private var running = false
    @State private var log: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Delete “\(item.title)” everywhere", systemImage: "trash").font(.title3.bold())
            Text("Choose what to remove. This can't be undone.").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Delete the files and remove it from \(item.kind == .movie ? "Radarr" : "Sonarr")", isOn: $files)
                Toggle("Don't let import lists add it back", isOn: $exclusion).disabled(!files).padding(.leading, 20)
                if !requestIDs.isEmpty || seerrMediaID != nil {
                    Toggle("Remove the request in Seerr (it can be requested again)", isOn: $request)
                }
                if !downloadIDs.isEmpty, app.torrents != nil {
                    Toggle("Remove \(downloadIDs.count) torrent\(downloadIDs.count == 1 ? "" : "s") from qBittorrent (stops seeding)", isOn: $torrents)
                }
                if app.hasMediaServer { Toggle("Refresh your media server libraries", isOn: $rescan) }
            }
            if !log.isEmpty {
                VStack(alignment: .leading, spacing: 3) { ForEach(log, id: \.self) { Text($0).font(.caption.monospaced()) } }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(.black.opacity(0.2), in: .rect(cornerRadius: 8))
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(running)
                Button(role: .destructive) { run() } label: { Text(running ? "Deleting…" : "Delete") }
                    .keyboardShortcut(.defaultAction).disabled(running)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func run() {
        running = true
        Task {
            if files {
                do {
                    switch item.source {
                    case .radarr(let id): try await app.radarr?.client.deleteMovie(id: id, deleteFiles: true, addExclusion: exclusion)
                    case .sonarr(let id): try await app.sonarr?.client.deleteSeries(id: id, deleteFiles: true, addExclusion: exclusion)
                    default: break
                    }
                    log.append("✓ Files deleted, removed from \(item.kind == .movie ? "Radarr" : "Sonarr")")
                } catch { log.append("✗ \(error.localizedDescription)") }
            }
            if request, let seerr = app.seerr?.client {
                for id in requestIDs { try? await seerr.deleteRequest(id: id) }
                if let m = seerrMediaID { try? await seerr.deleteMedia(id: m) }
                log.append("✓ Request cleared in Seerr")
            }
            if torrents, !downloadIDs.isEmpty, let qb = app.torrents {
                do { try await qb.client.delete(downloadIDs.map { $0.lowercased() }, deleteFiles: true); log.append("✓ Torrents removed") }
                catch { log.append("✗ qBittorrent: \(error.localizedDescription)") }
            }
            if rescan {
                for s in app.allMediaServers { for l in s.libraries where l.type == .movies || l.type == .shows { try? await s.provider.scanLibrary(l.id) } }
                log.append("✓ Media server refreshing")
            }
            running = false
            app.flash("\(item.title) was removed")
            try? await Task.sleep(for: .seconds(1.2))
            dismiss(); done()
        }
    }
}
