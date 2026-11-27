import SwiftUI
import PilothouseKit
import PilothouseUI

/// A set of library item ids targeted by a bulk action (sheet item).
struct BulkIDs: Identifiable {
    let id = UUID()
    let ids: [Int]
    var count: Int { ids.count }
}

/// "Edit N items" sheet for the Radarr/Sonarr bulk editor. Every field defaults to "No Change".
struct ArrBulkEditSheet: View {
    enum Kind { case radarr, sonarr }

    var kind: Kind
    var count: Int
    var profiles: [ArrQualityProfile]
    var rootFolders: [ArrRootFolder]
    var tags: [ArrTag]
    var createTag: ((String) async -> ArrTag?)?
    var onApply: (ArrEditorChanges) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var monitored: Bool?
    @State private var profile: Int?
    @State private var rootFolder: String?
    @State private var moveFiles = false
    @State private var tagMode = ArrApplyTags.add
    @State private var tagSelection = Set<Int>()
    @State private var allTags: [ArrTag] = []
    @State private var availability: String?
    @State private var seriesType: String?
    @State private var seasonFolder: Bool?
    @State private var saving = false

    private var noun: String { kind == .radarr ? (count == 1 ? "Movie" : "Movies") : "Series" }

    private var changes: ArrEditorChanges {
        let editTags = !tagSelection.isEmpty || tagMode == .replace
        return ArrEditorChanges(
            monitored: monitored, qualityProfileId: profile, rootFolderPath: rootFolder, moveFiles: moveFiles,
            tags: editTags ? tagSelection.sorted() : nil, applyTags: tagMode,
            minimumAvailability: kind == .radarr ? availability : nil,
            seriesType: kind == .sonarr ? seriesType : nil,
            seasonFolder: kind == .sonarr ? seasonFolder : nil
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                SwiftUI.Section {
                    Picker("Monitored", selection: $monitored) {
                        Text("No Change").tag(Bool?.none)
                        Text("Monitored").tag(Bool?.some(true))
                        Text("Unmonitored").tag(Bool?.some(false))
                    }
                    Picker("Quality Profile", selection: $profile) {
                        Text("No Change").tag(Int?.none)
                        ForEach(profiles) { Text($0.name).tag(Int?.some($0.id)) }
                    }
                    if kind == .radarr {
                        Picker("Minimum Availability", selection: $availability) {
                            Text("No Change").tag(String?.none)
                            ForEach(RadarrAvailability.allCases) { Text($0.label).tag(String?.some($0.rawValue)) }
                        }
                    } else {
                        Picker("Series Type", selection: $seriesType) {
                            Text("No Change").tag(String?.none)
                            Text("Standard").tag(String?.some("standard"))
                            Text("Daily").tag(String?.some("daily"))
                            Text("Anime").tag(String?.some("anime"))
                        }
                        Picker("Season Folder", selection: $seasonFolder) {
                            Text("No Change").tag(Bool?.none)
                            Text("Yes").tag(Bool?.some(true))
                            Text("No").tag(Bool?.some(false))
                        }
                    }
                }
                SwiftUI.Section {
                    Picker("Root Folder", selection: $rootFolder) {
                        Text("No Change").tag(String?.none)
                        ForEach(rootFolders) { Text($0.path).tag(String?.some($0.path)) }
                    }
                    if rootFolder != nil {
                        Toggle("Move existing files to the new root folder", isOn: $moveFiles)
                    }
                }
                SwiftUI.Section("Tags") {
                    Picker("Apply", selection: $tagMode) {
                        ForEach(ArrApplyTags.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TagPicker(all: allTags, selected: $tagSelection, create: createTag.map { create in
                        { label in
                            let t = await create(label)
                            if let t, !allTags.contains(t) { allTags.append(t) }
                            return t
                        }
                    })
                    if tagMode == .replace {
                        Text(tagSelection.isEmpty ? "All tags will be removed." : "Existing tags will be replaced with the selection.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Text(changes.isEmpty ? "No changes" : "Changes apply to \(count) \(noun.lowercased())")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { save() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || changes.isEmpty)
            }
            .padding()
        }
        .frame(width: 540, height: kind == .radarr ? 560 : 600)
        .navigationTitle("Edit \(count) \(noun)")
        .onAppear { allTags = tags }
    }

    private func save() {
        saving = true
        let c = changes
        Task {
            do {
                try await onApply(c)
                app.flash("Updated \(count) \(noun.lowercased())")
                dismiss()
            } catch {
                app.flash(error.localizedDescription, .error)
            }
            saving = false
        }
    }
}

/// Shows what `GET /rename` would change and runs the rename for the chosen files.
struct RenamePreviewSheet: View {
    var title: String
    var load: () async throws -> [ArrRenameItem]
    var rename: (_ fileIds: [Int]) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var items: [ArrRenameItem] = []
    @State private var selected = Set<Int>()
    @State private var state: LoadState = .idle

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Rename Files").font(.title2.bold())
                    Text(title).foregroundStyle(.secondary)
                }
                Spacer()
                if items.count > 1 {
                    Button(selected.count == items.count ? "Select None" : "Select All") {
                        selected = selected.count == items.count ? [] : Set(items.map(\.id))
                    }
                }
            }
            .padding()
            Divider()
            Group {
                if state.isLoading {
                    LoadingView(label: "Checking file names…")
                } else if let e = state.error {
                    ErrorView(message: e) { Task { await reload() } }
                } else if items.isEmpty {
                    ContentUnavailableView("Nothing to Rename", systemImage: "checkmark.circle",
                                           description: Text("All files already match the naming format."))
                } else {
                    List(items) { item in row(item) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                if !items.isEmpty {
                    Text("\(selected.count) of \(items.count) files selected").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button {
                    let ids = items.map(\.id).filter(selected.contains)
                    app.run("Renaming \(ids.count) file\(ids.count == 1 ? "" : "s")") { try await rename(ids) }
                    dismiss()
                } label: { Label("Rename", systemImage: "pencil") }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty)
            }
            .padding()
        }
        .frame(minWidth: 640, idealWidth: 820, minHeight: 380, idealHeight: 520)
        .task { await reload() }
    }

    private func row(_ item: ArrRenameItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(
                get: { selected.contains(item.id) },
                set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            VStack(alignment: .leading, spacing: 4) {
                if let season = item.seasonNumber {
                    Pill(text: episodeLabel(season: season, episodes: item.episodeNumbers ?? []), color: .indigo)
                }
                Label(item.existingPath, systemImage: "minus.circle")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                Label(item.newPath, systemImage: "plus.circle")
                    .foregroundStyle(.green)
                    .textSelection(.enabled)
            }
            .font(.callout)
        }
        .padding(.vertical, 4)
    }

    private func episodeLabel(season: Int, episodes: [Int]) -> String {
        let s = String(format: "S%02d", season)
        guard let first = episodes.min() else { return s }
        let last = episodes.max() ?? first
        return first == last ? s + String(format: "E%02d", first) : s + String(format: "E%02d-E%02d", first, last)
    }

    private func reload() async {
        state = .loading
        do {
            items = try await load()
            selected = Set(items.map(\.id))
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}
