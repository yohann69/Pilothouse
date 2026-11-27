import SwiftUI
import PilothouseKit
import PilothouseUI

/// Sonarr season pass: per-season monitoring for many series, plus bulk presets for a selection.
struct SeasonPassSheet: View {
    @Bindable var store: SonarrStore
    var initialSelection: Set<Int> = []

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var selection = Set<Int>()
    @State private var filter = ""
    @State private var busy = Set<Int>()

    private var rows: [SonarrSeries] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        return store.series
            .filter { $0.id != nil && (q.isEmpty || $0.title.localizedCaseInsensitiveContains(q)) }
            .sorted { $0.sortKey.localizedStandardCompare($1.sortKey) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Season Pass").font(.title2.bold())
                    Text("Click a season to toggle its monitoring. Changes are saved immediately.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                TextField("Filter", text: $filter).textFieldStyle(.roundedBorder).frame(width: 180)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            List(rows, id: \.stableID) { s in row(s) }
            Divider()
            HStack {
                let visible = Set(rows.compactMap(\.id))
                Button(visible.isSubset(of: selection) && !visible.isEmpty ? "Select None" : "Select All") {
                    if visible.isSubset(of: selection) { selection.subtract(visible) } else { selection.formUnion(visible) }
                }
                Text("\(selection.count) selected").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    ForEach(SonarrSeasonPassPreset.allCases) { preset in
                        Button(preset.label) { apply(preset) }
                    }
                } label: { Label("Apply to Selected", systemImage: "bookmark") }
                    .menuStyle(.button)
                    .buttonStyle(.glassProminent)
                    .fixedSize()
                    .disabled(selection.isEmpty)
            }
            .padding()
        }
        .frame(minWidth: 720, idealWidth: 900, maxWidth: .infinity, minHeight: 480, idealHeight: 640, maxHeight: .infinity)
        .onAppear { selection = initialSelection }
    }

    private func row(_ s: SonarrSeries) -> some View {
        let id = s.id ?? 0
        return HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(
                get: { selection.contains(id) },
                set: { if $0 { selection.insert(id) } else { selection.remove(id) } }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            RemoteImage(store.posterURLs(s, width: 92), pixelWidth: 60) { GeneratedArtwork(title: s.title, symbol: "tv") }.frame(width: 28, height: 42).clipShape(.rect(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        toggleSeries(s)
                    } label: {
                        Image(systemName: s.monitored == true ? "bookmark.fill" : "bookmark")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(s.monitored == true ? Color.accentColor : .secondary)
                    .help(s.monitored == true ? "Series monitored" : "Series unmonitored")
                    Text(s.title).font(.callout.weight(.medium)).lineLimit(1)
                    if busy.contains(id) { ProgressView().controlSize(.small) }
                }
                FlowLayout(spacing: 6) {
                    ForEach((s.seasons ?? []).sorted { $0.seasonNumber < $1.seasonNumber }) { season in
                        Button { toggleSeason(s, season) } label: {
                            Label(seasonLabel(season), systemImage: season.monitored ? "bookmark.fill" : "bookmark")
                        }
                        .buttonStyle(.glass)
                        .tint(season.monitored ? .accentColor : nil)
                        .controlSize(.small)
                        .disabled(busy.contains(id))
                    }
                }
                .opacity(s.monitored == true ? 1 : 0.6)
            }
        }
        .padding(.vertical, 4)
    }

    private func seasonLabel(_ season: SonarrSeason) -> String {
        let name = season.seasonNumber == 0 ? "Specials" : "S\(season.seasonNumber)"
        guard let st = season.statistics, let total = st.totalEpisodeCount, total > 0 else { return name }
        return "\(name) · \(st.episodeFileCount ?? 0)/\(total)"
    }

    private func toggleSeason(_ s: SonarrSeries, _ season: SonarrSeason) {
        guard let id = s.id else { return }
        busy.insert(id)
        app.run {
            defer { busy.remove(id) }
            try await store.client.setSeasonMonitored(seriesId: id, seasonNumber: season.seasonNumber, monitored: !season.monitored)
            await store.reload(seriesId: id)
        }
    }

    private func toggleSeries(_ s: SonarrSeries) {
        guard let id = s.id else { return }
        let target = !(s.monitored ?? false)
        busy.insert(id)
        app.run {
            defer { busy.remove(id) }
            try await store.client.editSeries(ids: [id], ArrEditorChanges(monitored: target))
            await store.reload(seriesId: id)
        }
    }

    private func apply(_ preset: SonarrSeasonPassPreset) {
        let ids = selection.sorted()
        busy.formUnion(ids)
        app.run("\(preset.label) · \(ids.count) series") {
            defer { busy.subtract(ids) }
            try await store.client.seasonPass(seriesIds: ids, preset: preset)
            await store.load(force: true)
        }
    }
}
