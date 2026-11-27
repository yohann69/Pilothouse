import SwiftUI
import Charts
import PilothouseKit
import PilothouseUI

/// Manage → Storage: where the space goes (disks, quality, genres, biggest titles) and what could be freed.
struct StorageInsightsView: View {
    @Environment(AppModel.self) private var app
    @State private var disks: [Drive] = []

    /// A drive holding media. *arr apps in containers often only see their own disk, while the root folders
    /// (the real media drives) only report free space: total and used are then estimated from the library.
    struct Drive: Identifiable {
        let id: String
        let title: String
        let paths: [String]
        let free: Int64
        let total: Int64?
        var usedFraction: Double { total.map { $0 > 0 ? Double($0 - free) / Double($0) : 0 } ?? 0 }
    }
    @State private var index = MediaIndex()

    struct Entry: Identifiable {
        let id: String
        let title: String
        let kind: String
        let size: Int64
        let quality: String
        let genres: [String]
        let added: Date?
        let poster: [URL?]
        let item: CinemaItem?
    }

    private var entries: [Entry] {
        let library = CinemaCatalog.movies(app) + CinemaCatalog.shows(app)
        var out: [Entry] = []
        for s in app.allRadarr {
            for m in s.movies where m.fileSize > 0 {
                let item = library.first { $0.source == .radarr(m.id ?? -1) }
                out.append(Entry(id: "m\(m.id ?? 0)", title: m.title, kind: "Movies", size: m.fileSize,
                                 quality: m.movieFile?.quality?.quality?.name ?? "Unknown", genres: m.genres ?? [], added: m.added,
                                 poster: s.posterURLs(m, width: 185), item: item))
            }
        }
        for s in app.allSonarr {
            for series in s.series where (series.statistics?.sizeOnDisk ?? 0) > 0 {
                let item = library.first { $0.source == .sonarr(series.id ?? -1) }
                out.append(Entry(id: "s\(series.id ?? 0)", title: series.title, kind: "Shows", size: series.statistics?.sizeOnDisk ?? 0,
                                 quality: "Series", genres: series.genres ?? [], added: series.added, poster: s.posterURLs(series, width: 185), item: item))
            }
        }
        return out.sorted { $0.size > $1.size }
    }

    /// Big, old, and unwatched (or watched long ago): the best candidates to free space.
    private var reclaim: [Entry] {
        let cutoff = Date.now.addingTimeInterval(-120 * 86_400)
        return entries.filter { e in
            guard let item = e.item, (e.added ?? .now) < cutoff else { return false }
            if let watched = index.entry(for: item)?.item.lastViewedAt { return watched < cutoff }
            return !index.watched(item)
        }
        .prefix(12).map { $0 }
    }

    var body: some View {
        let all = entries
        let total = all.reduce(Int64(0)) { $0 + $1.size }
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                // Disks
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: Space.m)], spacing: Space.m) {
                    ForEach(disks) { d in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "internaldrive").foregroundStyle(.tint)
                                Text(d.title).font(.headline).lineLimit(1)
                                Spacer()
                                Text("\(d.free.byteString) free").font(.caption).foregroundStyle(d.usedFraction > 0.9 ? .red : .secondary)
                            }
                            if let total = d.total {
                                ProgressView(value: d.usedFraction).tint(d.usedFraction > 0.9 ? .red : d.usedFraction > 0.75 ? .orange : .accentColor)
                                Text("\((total - d.free).byteString) of \(total.byteString) used").font(.caption).foregroundStyle(.secondary)
                            } else {
                                let lib = total
                                ProgressView(value: lib > 0 ? Double(lib) / Double(lib + d.free) : 0).tint(.accentColor)
                                Text("Library \(lib.byteString) · \(d.free.byteString) free (the drive's total isn't reported)").font(.caption).foregroundStyle(.secondary)
                            }
                            Text(d.paths.joined(separator: " · ")).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1)
                        }
                        .padding(Space.m)
                        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
                    }
                }
                HStack(spacing: Space.m) {
                    StatTile(title: "Library size", value: total.byteString, symbol: "externaldrive.fill")
                    StatTile(title: "Movies", value: all.filter { $0.kind == "Movies" }.reduce(Int64(0)) { $0 + $1.size }.byteString, symbol: "film", tint: .orange)
                    StatTile(title: "Shows", value: all.filter { $0.kind == "Shows" }.reduce(Int64(0)) { $0 + $1.size }.byteString, symbol: "tv", tint: .blue)
                }
                HStack(alignment: .top, spacing: Space.l) {
                    card("Movies by quality") {
                        let byQuality = Dictionary(grouping: all.filter { $0.kind == "Movies" }, by: \.quality)
                            .map { (q: $0.key, size: $0.value.reduce(Int64(0)) { $0 + $1.size }) }.sorted { $0.size > $1.size }
                        Chart(byQuality, id: \.q) { r in
                            SectorMark(angle: .value("Size", r.size), innerRadius: .ratio(0.6), angularInset: 1.5)
                                .foregroundStyle(by: .value("Quality", r.q)).cornerRadius(3)
                        }
                        .frame(height: 220)
                    }
                    card("Space by genre") {
                        var byGenre: [String: Int64] = [:]
                        let _ = all.forEach { e in if let g = e.genres.first { byGenre[g, default: 0] += e.size } }
                        let rows = byGenre.sorted { $0.value > $1.value }.prefix(8).map { (g: $0.key, size: $0.value) }
                        let top = max(1, rows.first?.size ?? 1)
                        VStack(spacing: 7) {
                            ForEach(rows, id: \.g) { r in
                                HStack(spacing: 10) {
                                    Text(r.g).font(.caption).lineLimit(1).frame(width: 96, alignment: .trailing)
                                    GeometryReader { geo in
                                        Capsule().fill(Color.accentColor.gradient)
                                            .frame(width: max(4, geo.size.width * Double(r.size) / Double(top)))
                                    }
                                    .frame(height: 10)
                                    Text(r.size.byteString).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 62, alignment: .trailing)
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(r.g), \(r.size.byteString)")
                            }
                        }
                        .frame(minHeight: 220, alignment: .top)
                    }
                }
                card("Biggest titles") {
                    ForEach(all.prefix(10)) { e in row(e, total: total) }
                }
                if !reclaim.isEmpty {
                    card("Could free \(reclaim.reduce(Int64(0)) { $0 + $1.size }.byteString)") {
                        Text("In your library for more than four months, and not watched recently.").font(.callout).foregroundStyle(.secondary)
                        ForEach(reclaim) { e in row(e, total: total) }
                    }
                }
            }
            .padding(Space.l)
        }
        .navigationTitle("Storage")
        .navigationSubtitle("\(all.count) titles on disk")
        .task {
            await CinemaLoader.refresh(app)        // the libraries may not have been opened yet
            var spaces: [ArrDiskSpace] = []
            var roots: [ArrRootFolder] = []
            for s in app.allRadarr { spaces += (try? await s.client.diskSpace()) ?? []; roots += (try? await s.client.rootFolders()) ?? [] }
            for s in app.allSonarr { spaces += (try? await s.client.diskSpace()) ?? []; roots += (try? await s.client.rootFolders()) ?? [] }
            disks = Self.drives(spaces: spaces, roots: roots)
            await index.load(app)
        }
    }

    /// One card per drive that holds a root folder. A root folder whose free space doesn't match the disk
    /// it seems to sit on is on its own mount (common with containers): it gets its own card.
    static func drives(spaces: [ArrDiskSpace], roots: [ArrRootFolder]) -> [Drive] {
        let gb: Int64 = 1_000_000_000
        var out: [Drive] = []
        func sameDrive(_ a: Int64, _ b: Int64) -> Bool { abs(a - b) < 2 * gb }
        for r in roots {
            guard let free = r.freeSpace else { continue }
            let disk = spaces.filter { r.path.hasPrefix($0.path) }.max { $0.path.count < $1.path.count }
            let matched = disk.flatMap { sameDrive($0.freeSpace, free) ? $0 : nil }
            if let i = out.firstIndex(where: { sameDrive($0.free, free) && $0.total == matched?.totalSpace }) {
                let d = out[i]
                if !d.paths.contains(r.path) { out[i] = Drive(id: d.id, title: d.title, paths: d.paths + [r.path], free: d.free, total: d.total) }
            } else {
                out.append(Drive(id: r.path, title: matched?.label ?? (matched.map { $0.path == "/" ? "System disk" : $0.path } ?? "Media drive"),
                                 paths: [r.path], free: free, total: matched?.totalSpace))
            }
        }
        if out.isEmpty {   // no root folders: fall back to the reported disks
            var seen = Set<Int64>()
            out = spaces.filter { seen.insert($0.totalSpace).inserted }
                .map { Drive(id: $0.path, title: $0.label ?? $0.path, paths: [$0.path], free: $0.freeSpace, total: $0.totalSpace) }
        }
        return out
    }

    private func card<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(LocalizedStringKey(title)).font(.headline)
            content()
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
    }

    private func row(_ e: Entry, total: Int64) -> some View {
        HStack(spacing: Space.s) {
            RemoteImage(e.poster, pixelWidth: 120) { GeneratedArtwork(title: e.title) }
                .frame(width: 28, height: 42).clipShape(.rect(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 1) {
                Text(e.title).font(.callout.weight(.medium)).lineLimit(1)
                Text("\(e.kind == "Movies" ? e.quality : "Series") · added \(e.added.map { Fmt.relative($0) } ?? "—")").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            ProgressView(value: total > 0 ? Double(e.size) / Double(all(total)) : 0).frame(width: 90)
            Text(e.size.byteString).font(.callout.monospacedDigit()).frame(width: 80, alignment: .trailing)
        }
    }

    /// Bars are relative to the biggest title, not the total, so they stay readable.
    private func all(_ total: Int64) -> Int64 { entries.first?.size ?? max(1, total) }
}
