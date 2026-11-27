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
        s.upcoming = [.init(id: "u", title: "Harbour Lights", subtitle: "S2 · E6", date: .now.addingTimeInterval(86_400), image: nil)]
        s.pendingRequests = 2
        s.requests = [.init(id: "", title: "The Grand Voyage", subtitle: "Alex", progress: nil, image: nil)]
        s.servicesTotal = 4; s.servicesOK = 4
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
            Text(LocalizedStringKey(text)).font(.caption).foregroundStyle(paper.opacity(0.7)).multilineTextAlignment(.center)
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
                Text(LocalizedStringKey(heading)).textCase(.uppercase).font(.system(size: 10, weight: .heavy)).tracking(1.5).foregroundStyle(accent)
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

// MARK: - Upcoming

struct UpcomingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PilothouseUpcoming", provider: SnapshotProvider()) { e in
            UpcomingView(items: e.snapshot?.upcoming ?? [])
                .containerBackground(for: .widget) { ink }
                .widgetURL(URL(string: "pilothouse://section/calendar"))
        }
        .configurationDisplayName("Upcoming")
        .description("New episodes and movie releases this week.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct UpcomingView: View {
    let items: [WidgetSnapshot.Upcoming]
    @Environment(\.widgetFamily) private var family

    private func day(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return String(localized: "Today") }
        if cal.isDateInTomorrow(d) { return String(localized: "Tomorrow") }
        return d.formatted(.dateTime.weekday(.wide))
    }

    var body: some View {
        let upcoming = items.filter { $0.date > .now.addingTimeInterval(-6 * 3600) }
        if upcoming.isEmpty {
            Empty(text: String(localized: "Nothing new this week"))
        } else if family == .systemSmall, let u = upcoming.first {
            ZStack(alignment: .bottomLeading) {
                if let img = SnapshotProvider.image(u.image) { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
                LinearGradient(colors: [.clear, ink.opacity(0.96)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(day(u.date).uppercased()).font(.system(size: 10, weight: .heavy)).tracking(1.2).foregroundStyle(ember)
                    Text(u.title).font(.system(size: 14, weight: .bold, design: .serif)).foregroundStyle(paper).lineLimit(2)
                    Text(u.subtitle).font(.system(size: 10)).foregroundStyle(paper.opacity(0.75)).lineLimit(1)
                }
                .padding(12)
            }
            .padding(-16)
        } else {
            VStack(alignment: .leading, spacing: 7) {
                Text("COMING UP").font(.system(size: 10, weight: .heavy)).tracking(1.5).foregroundStyle(ember)
                ForEach(upcoming.prefix(family == .systemLarge ? 7 : 3)) { u in
                    HStack(spacing: 10) {
                        Group {
                            if let img = SnapshotProvider.image(u.image) { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
                            else { Rectangle().fill(.white.opacity(0.08)) }
                        }
                        .frame(width: 26, height: 38).clipShape(.rect(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(u.title).font(.system(size: 12, weight: .bold, design: .serif)).foregroundStyle(paper).lineLimit(1)
                            Text(u.subtitle).font(.system(size: 10)).foregroundStyle(paper.opacity(0.65)).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(day(u.date)).font(.system(size: 10, weight: .semibold)).foregroundStyle(ember)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - Requests

struct RequestsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PilothouseRequests", provider: SnapshotProvider()) { e in
            RequestsView(snapshot: e.snapshot)
                .containerBackground(for: .widget) { ink }
                .widgetURL(URL(string: "pilothouse://section/requests"))
        }
        .configurationDisplayName("Requests")
        .description("Requests waiting for your approval.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct RequestsView: View {
    let snapshot: WidgetSnapshot?
    @Environment(\.widgetFamily) private var family
    var body: some View {
        if let s = snapshot {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(s.pendingRequests)").font(.system(size: family == .systemSmall ? 40 : 30, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(s.pendingRequests > 0 ? ember : paper.opacity(0.5))
                    Text(s.pendingRequests == 1 ? "request waiting" : "requests waiting").font(.system(size: 12, weight: .semibold)).foregroundStyle(paper.opacity(0.75))
                }
                if s.requests.isEmpty {
                    Spacer()
                    Text("All caught up").font(.caption).foregroundStyle(paper.opacity(0.6))
                } else {
                    HStack(spacing: 6) {
                        ForEach(s.requests.prefix(family == .systemSmall ? 3 : 5)) { r in
                            VStack(alignment: .leading, spacing: 3) {
                                Group {
                                    if let img = SnapshotProvider.image(r.image) { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
                                    else { Rectangle().fill(.white.opacity(0.08)) }
                                }
                                .frame(width: family == .systemSmall ? 38 : 50, height: family == .systemSmall ? 57 : 75)
                                .clipShape(.rect(cornerRadius: 5))
                                if family != .systemSmall {
                                    Text(r.subtitle).font(.system(size: 9)).foregroundStyle(paper.opacity(0.6)).lineLimit(1).frame(width: 50, alignment: .leading)
                                }
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        } else {
            Empty(text: String(localized: "Open Pilothouse to see your requests"))
        }
    }
}

// MARK: - Stack health

struct StackHealthWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PilothouseHealth", provider: SnapshotProvider()) { e in
            HealthView(snapshot: e.snapshot)
                .containerBackground(for: .widget) { ink }
                .widgetURL(URL(string: "pilothouse://section/system"))
        }
        .configurationDisplayName("Stack Health")
        .description("Whether your services are up, and what needs attention.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct HealthView: View {
    let snapshot: WidgetSnapshot?
    @Environment(\.widgetFamily) private var family

    private func color(_ level: String) -> Color {
        switch level { case "offline", "error": Color(red: 1, green: 0.38, blue: 0.35); case "warning": .orange; default: .green }
    }

    var body: some View {
        if let s = snapshot, s.servicesTotal > 0 {
            let fraction = Double(s.servicesOK) / Double(s.servicesTotal)
            let tint: Color = s.health.contains { $0.level == "offline" || $0.level == "error" } ? color("error") : s.health.isEmpty ? .green : .orange
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    Circle().stroke(.white.opacity(0.1), lineWidth: 7)
                    Circle().trim(from: 0, to: fraction).stroke(tint, style: StrokeStyle(lineWidth: 7, lineCap: .round)).rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text("\(s.servicesOK)/\(s.servicesTotal)").font(.system(size: 17, weight: .heavy, design: .rounded).monospacedDigit()).foregroundStyle(paper)
                        Text(s.health.isEmpty ? "All good" : s.servicesOK == s.servicesTotal ? "up · notes" : "healthy").font(.system(size: 9, weight: .semibold)).foregroundStyle(paper.opacity(0.6))
                    }
                }
                .frame(width: family == .systemSmall ? 92 : 80, height: family == .systemSmall ? 92 : 80)
                .frame(maxWidth: family == .systemSmall ? .infinity : nil, maxHeight: family == .systemSmall ? .infinity : nil)
                if family != .systemSmall {
                    VStack(alignment: .leading, spacing: 6) {
                        if s.health.isEmpty {
                            Text("Every service answers and reports no problem.").font(.system(size: 12)).foregroundStyle(paper.opacity(0.75))
                        }
                        ForEach(s.health.prefix(3)) { h in
                            HStack(alignment: .top, spacing: 6) {
                                Circle().fill(color(h.level)).frame(width: 7, height: 7).padding(.top, 4)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(h.service).font(.system(size: 11, weight: .bold)).foregroundStyle(paper)
                                    Text(h.message).font(.system(size: 10)).foregroundStyle(paper.opacity(0.65)).lineLimit(2)
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        } else {
            Empty(text: String(localized: "Open Pilothouse to check your stack"))
        }
    }
}

@main
struct PilothouseWidgetBundle: WidgetBundle {
    var body: some Widget {
        DownloadsWidget()
        ContinueWatchingWidget()
        UpcomingWidget()
        RequestsWidget()
        StackHealthWidget()
        LeavingSoonWidget()
    }
}
