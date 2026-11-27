import WidgetKit
import SwiftUI

// MARK: - Timeline

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: .now, snapshot: .preview) }
    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(SnapshotEntry(date: .now, snapshot: Self.load() ?? (context.isPreview ? .preview : nil)))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        // The app reloads timelines when its data changes; this is only a safety net.
        completion(Timeline(entries: [SnapshotEntry(date: .now, snapshot: Self.load())], policy: .after(.now.addingTimeInterval(15 * 60))))
    }

    static func load() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: WidgetSnapshot.directory.appending(path: WidgetSnapshot.fileName)) else { return nil }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try? d.decode(WidgetSnapshot.self, from: data)
    }
    static func image(_ name: String?) -> NSImage? {
        guard let name else { return nil }
        return NSImage(contentsOf: WidgetSnapshot.directory.appending(path: name))
    }
}

extension WidgetSnapshot {
    static var preview: WidgetSnapshot {
        var s = WidgetSnapshot()
        s.downSpeed = 12_400_000; s.upSpeed = 840_000
        s.downloads = [.init(id: "1", name: "The Grand Voyage (2024)", progress: 0.62, speed: 9_100_000, eta: 540),
                       .init(id: "2", name: "Harbour Lights S02E05", progress: 0.18, speed: 3_300_000, eta: 1_900)]
        s.continueWatching = [.init(id: "x", title: "The Grand Voyage", subtitle: "42 min left", progress: 0.6, image: nil)]
        s.leaving = [.init(id: "y", title: "Harbour Lights", subtitle: "Leaving in 2 days", progress: nil, image: nil)]
        return s
    }
}

// MARK: - Style

private let ink = Color(red: 0.035, green: 0.035, blue: 0.045)
private let paper = Color(red: 0.96, green: 0.94, blue: 0.90)
private let ember = Color(red: 1.0, green: 0.62, blue: 0.32)

private struct Empty: View {
    let text: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "film.stack").font(.title2).foregroundStyle(ember)
            Text(text).font(.caption).foregroundStyle(paper.opacity(0.7)).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Downloads

struct DownloadsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PilothouseDownloads", provider: SnapshotProvider()) { e in
            DownloadsView(snapshot: e.snapshot)
                .containerBackground(for: .widget) { ink }
                .widgetURL(URL(string: "pilothouse://section/torrents"))
        }
        .configurationDisplayName("Downloads")
        .description("Live download and upload speed, and what's downloading.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct DownloadsView: View {
    let snapshot: WidgetSnapshot?
    @Environment(\.widgetFamily) private var family
    var body: some View {
        if let s = snapshot {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Label(WidgetSnapshot.speed(s.downSpeed), systemImage: "arrow.down").foregroundStyle(.blue)
                    if family != .systemSmall { Label(WidgetSnapshot.speed(s.upSpeed), systemImage: "arrow.up").foregroundStyle(.green) }
                }
                .font(.system(size: family == .systemSmall ? 15 : 13, weight: .bold).monospacedDigit())
                if family == .systemSmall {
                    Label(WidgetSnapshot.speed(s.upSpeed), systemImage: "arrow.up").foregroundStyle(.green).font(.system(size: 13, weight: .semibold).monospacedDigit())
                    Spacer()
                    Text("\(s.downloads.count) downloading").font(.caption).foregroundStyle(paper.opacity(0.7))
                } else if s.downloads.isEmpty {
                    Spacer(); Text("Nothing downloading").font(.callout).foregroundStyle(paper.opacity(0.6)); Spacer()
                } else {
                    ForEach(s.downloads.prefix(family == .systemLarge ? 7 : 3)) { d in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(d.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(paper).lineLimit(1)
                                Spacer()
                                Text("\(Int(d.progress * 100))%").font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(paper.opacity(0.7))
                            }
                            ProgressView(value: d.progress).tint(.blue)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(paper)
        } else {
            Empty(text: "Open Pilothouse to see your downloads")
        }
    }
}

// MARK: - Continue watching

struct ContinueWatchingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PilothouseContinue", provider: SnapshotProvider()) { e in
            TitlesView(titles: e.snapshot?.continueWatching ?? [], empty: "Nothing in progress", heading: "Continue Watching", accent: ember)
                .containerBackground(for: .widget) { ink }
        }
        .configurationDisplayName("Continue Watching")
        .description("Pick up where you left off.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Leaving soon

struct LeavingSoonWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PilothouseLeaving", provider: SnapshotProvider()) { e in
            TitlesView(titles: e.snapshot?.leaving ?? [], empty: "Nothing is leaving your library", heading: "Leaving Soon",
                       accent: Color(red: 1, green: 0.42, blue: 0.35))
                .containerBackground(for: .widget) { ink }
        }
        .configurationDisplayName("Leaving Soon")
        .description("Titles your cleanup rules will remove soon.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct TitlesView: View {
    let titles: [WidgetSnapshot.Title]
    let empty: String
    let heading: String
    let accent: Color
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if titles.isEmpty {
            Empty(text: empty)
        } else if family == .systemSmall, let t = titles.first {
            Link(destination: URL(string: "pilothouse://title/\(t.id)")!) {
                ZStack(alignment: .bottomLeading) {
                    if let img = SnapshotProvider.image(t.image) {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                    }
                    LinearGradient(colors: [.clear, ink.opacity(0.95)], startPoint: .center, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.system(size: 14, weight: .bold, design: .serif)).foregroundStyle(paper).lineLimit(2)
                        Text(t.subtitle).font(.system(size: 11, weight: .semibold)).foregroundStyle(accent)
                        if let p = t.progress { ProgressView(value: p).tint(accent) }
                    }
                    .padding(12)
                }
            }
            .padding(-16)   // full-bleed artwork inside the widget's margins
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(heading.uppercased()).font(.system(size: 10, weight: .heavy)).tracking(1.5).foregroundStyle(accent)
                ForEach(titles.prefix(family == .systemLarge ? 5 : 2)) { t in
                    Link(destination: URL(string: "pilothouse://title/\(t.id)")!) {
                        HStack(spacing: 10) {
                            Group {
                                if let img = SnapshotProvider.image(t.image) { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
                                else { Rectangle().fill(.white.opacity(0.08)) }
                            }
                            .frame(width: family == .systemLarge ? 96 : 72, height: family == .systemLarge ? 54 : 40)
                            .clipShape(.rect(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(t.title).font(.system(size: 13, weight: .bold, design: .serif)).foregroundStyle(paper).lineLimit(1)
                                Text(t.subtitle).font(.system(size: 11)).foregroundStyle(paper.opacity(0.7)).lineLimit(1)
                                if let p = t.progress { ProgressView(value: p).tint(accent) }
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

@main
struct PilothouseWidgetBundle: WidgetBundle {
    var body: some Widget {
        DownloadsWidget()
        ContinueWatchingWidget()
        LeavingSoonWidget()
    }
}
