import SwiftUI
import PilothouseKit
import PilothouseUI

/// Full settings for one *arr server (Radarr, Sonarr, Lidarr, Prowlarr): every schema-driven provider,
/// quality profiles, custom formats, root folders, blocklist, exclusions, tags, general config,
/// backups and updates.
struct ArrSettingsView: View {
    let endpoint: ArrEndpoint
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .indexers

    enum Tab: String, CaseIterable, Identifiable {
        case indexers, downloadClients, importLists, connections, metadata, profiles, formats, rootFolders, blocklist, tags, general, backups
        var id: String { rawValue }
        var title: String {
            switch self {
            case .indexers: String(localized: "Indexers")
            case .downloadClients: String(localized: "Download Clients")
            case .importLists: String(localized: "Import Lists")
            case .connections: String(localized: "Connections")
            case .metadata: String(localized: "Metadata")
            case .profiles: String(localized: "Quality Profiles")
            case .formats: String(localized: "Custom Formats")
            case .rootFolders: String(localized: "Root Folders")
            case .blocklist: String(localized: "Blocklist")
            case .tags: String(localized: "Tags")
            case .general: String(localized: "General")
            case .backups: String(localized: "Backups & Updates")
            }
        }
        var symbol: String {
            switch self {
            case .indexers: "list.bullet.rectangle"
            case .downloadClients: "arrow.down.circle"
            case .importLists: "list.star"
            case .connections: "bell.badge"
            case .metadata: "doc.text"
            case .profiles: "slider.horizontal.3"
            case .formats: "textformat"
            case .rootFolders: "folder"
            case .blocklist: "hand.raised"
            case .tags: "tag"
            case .general: "gearshape"
            case .backups: "externaldrive.badge.timemachine"
            }
        }
    }

    private var tabs: [Tab] {
        endpoint.kind == .prowlarr ? [.connections, .tags, .general, .backups] : Tab.allCases
    }

    var body: some View {
        NavigationSplitView {
            List(tabs, selection: Binding(get: { tab }, set: { if let t = $0 { tab = t } })) { t in
                Label(t.title, systemImage: t.symbol).tag(t)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            Group {
                switch tab {
                case .indexers: ProviderListView(client: endpoint.client, resource: .indexer)
                case .downloadClients: ProviderListView(client: endpoint.client, resource: .downloadClient)
                case .importLists: ImportListsPane(client: endpoint.client)
                case .connections: ProviderListView(client: endpoint.client, resource: .notification)
                case .metadata: ProviderListView(client: endpoint.client, resource: .metadata)
                case .profiles: QualityProfilesPane(client: endpoint.client)
                case .formats: CustomFormatsPane(client: endpoint.client)
                case .rootFolders: RootFoldersPane(client: endpoint.client)
                case .blocklist: BlocklistPane(client: endpoint.client)
                case .tags: TagManagerView(client: endpoint.client)
                case .general: GeneralConfigPane(client: endpoint.client, kind: endpoint.kind)
                case .backups: BackupsPane(client: endpoint.client)
                }
            }
            .id(tab)
            .navigationTitle(tab.title)
            .navigationSubtitle(endpoint.name)
        }
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .frame(minWidth: 980, minHeight: 640)
        .onAppear { if !tabs.contains(tab) { tab = tabs[0] } }
    }
}

// MARK: - Import lists + exclusions

private struct ImportListsPane: View {
    let client: ArrClient
    @Environment(AppModel.self) private var app
    @State private var showExclusions = false
    @State private var exclusions: [JSONValue] = []

    var body: some View {
        VStack(spacing: 0) {
            ProviderListView(client: client, resource: .importList)
            Divider()
            DisclosureGroup(isExpanded: $showExclusions) {
                List(exclusions.indices, id: \.self) { i in
                    let e = exclusions[i]
                    HStack {
                        Text(e["title"]?.stringValue ?? e["movieTitle"]?.stringValue ?? e["artistName"]?.stringValue ?? "—")
                        if let y = e["year"]?.intValue ?? e["movieYear"]?.intValue, y > 0 { Text(String(y)).foregroundStyle(.secondary) }
                        Spacer()
                        Button("Remove") {
                            guard let id = e["id"]?.intValue else { return }
                            app.run("Exclusion removed") { try await client.deleteImportExclusion(id: id); await load() }
                        }
                        .controlSize(.small)
                    }
                }
                .frame(height: 200)
            } label: {
                Label("Exclusions (\(exclusions.count))", systemImage: "nosign").font(.headline)
            }
            .padding(Space.m)
        }
        .task { await load() }
    }

    private func load() async { exclusions = (try? await client.importExclusions()) ?? [] }
}

// MARK: - Quality profiles

private struct QualityProfilesPane: View {
    let client: ArrClient
    @Environment(AppModel.self) private var app
    @State private var profiles: [JSONValue] = []
    @State private var formats: [JSONValue] = []
    @State private var editing: EditBox?
    @State private var confirmDelete: JSONValue?

    struct EditBox: Identifiable { let id = UUID(); var profile: JSONValue }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Profiles decide which qualities are grabbed and when to stop upgrading.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { newProfile() } label: { Label("Add Profile", systemImage: "plus") }.buttonStyle(.glassProminent)
            }
            .padding(Space.m)
            List(profiles.indices, id: \.self) { i in
                let p = profiles[i]
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p["name"]?.stringValue ?? "").font(.body.weight(.medium))
                        FlowLayout(spacing: 4) {
                            ForEach(Array(QualityItem.flatten(p["items"]).filter(\.allowed).prefix(10).enumerated()), id: \.offset) { _, q in
                                Pill(text: q.name, color: q.id == p["cutoff"]?.intValue ? .green : .secondary)
                            }
                        }
                    }
                    Spacer()
                    if p["upgradeAllowed"]?.boolValue == true { Pill(text: "Upgrades", color: .blue, symbol: "arrow.up.circle") }
                    Button("Edit") { editing = EditBox(profile: p) }.buttonStyle(.glass).controlSize(.small)
                }
                .padding(.vertical, 3)
                .contextMenu {
                    Button("Edit…") { editing = EditBox(profile: p) }
                    Button("Clone…") { var c = p; c["id"] = nil; c["name"] = .string((p["name"]?.stringValue ?? "") + " (copy)"); editing = EditBox(profile: c) }
                    Divider()
                    Button("Delete…", role: .destructive) { confirmDelete = p }
                }
            }
        }
        .task { await load() }
        .sheet(item: $editing) { box in
            QualityProfileEditor(profile: box.profile, formats: formats) { saved in
                app.run("Saved \(saved["name"]?.stringValue ?? "")") { try await client.saveQualityProfile(saved); await load() }
            }
        }
        .confirmationDialog("Delete “\(confirmDelete?["name"]?.stringValue ?? "")”?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                guard let id = confirmDelete?["id"]?.intValue else { return }
                app.run("Profile deleted") { try await client.deleteQualityProfile(id: id); await load() }
            }
        } message: { Text("Profiles in use can't be deleted; the server will refuse.") }
    }

    private func newProfile() {
        app.run {
            var s = try await client.qualityProfileSchema()
            s["name"] = .string("New Profile")
            editing = EditBox(profile: s)
        }
    }

    private func load() async {
        async let p = client.qualityProfilesRaw()
        async let f = client.customFormats()
        profiles = (try? await p) ?? []
        formats = (try? await f) ?? []
    }
}

/// One entry of a profile's `items` tree (a quality or a group).
struct QualityItem: Identifiable, Hashable {
    var id: Int
    var name: String
    var allowed: Bool
    var isGroup: Bool

    static func flatten(_ items: JSONValue?) -> [QualityItem] {
        (items?.arrayValue ?? []).reversed().map { it in
            if let q = it["quality"] {
                return QualityItem(id: q["id"]?.intValue ?? 0, name: q["name"]?.stringValue ?? "", allowed: it["allowed"]?.boolValue ?? false, isGroup: false)
            }
            return QualityItem(id: it["id"]?.intValue ?? 0, name: it["name"]?.stringValue ?? "Group", allowed: it["allowed"]?.boolValue ?? false, isGroup: true)
        }
    }
}

private struct QualityProfileEditor: View {
    @State var profile: JSONValue
    let formats: [JSONValue]
    let save: (JSONValue) -> Void
    @Environment(\.dismiss) private var dismiss

    /// Servarr stores items lowest-first; the UI shows best-first like the web UI.
    private var items: [JSONValue] { (profile["items"]?.arrayValue ?? []).reversed() }

    private func setItems(_ new: [JSONValue]) { profile["items"] = .array(new.reversed()) }

    private func itemID(_ it: JSONValue) -> Int { it["quality"]?["id"]?.intValue ?? it["id"]?.intValue ?? 0 }
    private func itemName(_ it: JSONValue) -> String { it["quality"]?["name"]?.stringValue ?? it["name"]?.stringValue ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: Binding(get: { profile["name"]?.stringValue ?? "" }, set: { profile["name"] = .string($0) }))
                Toggle("Upgrades allowed", isOn: Binding(get: { profile["upgradeAllowed"]?.boolValue ?? false }, set: { profile["upgradeAllowed"] = .bool($0) }))
                Picker("Upgrade until", selection: Binding(get: { profile["cutoff"]?.intValue ?? 0 }, set: { profile["cutoff"] = JSONValue($0) })) {
                    ForEach(items.filter { $0["allowed"]?.boolValue == true }.map { (itemID($0), itemName($0)) }, id: \.0) { Text($0.1).tag($0.0) }
                }
                .disabled(profile["upgradeAllowed"]?.boolValue != true)
                SwiftUI.Section {
                    List {
                        ForEach(items.indices, id: \.self) { i in
                            let it = items[i]
                            HStack {
                                Toggle(isOn: Binding(get: { it["allowed"]?.boolValue ?? false }, set: { v in
                                    var all = items; all[i]["allowed"] = .bool(v); setItems(all)
                                })) {
                                    HStack {
                                        Text(itemName(it))
                                        if let subs = it["items"]?.arrayValue, !subs.isEmpty {
                                            Text(subs.compactMap { $0["quality"]?["name"]?.stringValue }.joined(separator: ", "))
                                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                }
                                Spacer()
                                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                            }
                        }
                        .onMove { from, to in var all = items; all.move(fromOffsets: from, toOffset: to); setItems(all) }
                    }
                    .frame(height: 260)
                } header: { Text("Qualities (best first — drag to reorder)") }
                if !(profile["formatItems"]?.arrayValue ?? []).isEmpty || !formats.isEmpty {
                    SwiftUI.Section("Custom format scores") {
                        numberRow("Minimum score", key: "minFormatScore")
                        numberRow("Upgrade until score", key: "cutoffFormatScore")
                        if profile["minUpgradeFormatScore"] != nil { numberRow("Minimum score increment", key: "minUpgradeFormatScore") }
                        ForEach(formatItems.indices, id: \.self) { i in
                            let f = formatItems[i]
                            HStack {
                                Text(f["name"]?.stringValue ?? "")
                                Spacer()
                                TextField("", value: Binding(get: { f["score"]?.intValue ?? 0 }, set: { v in
                                    var all = formatItems; all[i]["score"] = JSONValue(v); profile["formatItems"] = .array(all)
                                }), format: .number)
                                .multilineTextAlignment(.trailing).frame(width: 80)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(profile); dismiss() }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    .disabled((profile["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(Space.m)
        }
        .frame(width: 560, height: 700)
        .onAppear(perform: ensureFormatItems)
    }

    private var formatItems: [JSONValue] { profile["formatItems"]?.arrayValue ?? [] }

    /// New formats created after the profile don't appear in its formatItems yet.
    private func ensureFormatItems() {
        var list = formatItems
        let known = Set(list.compactMap { $0["format"]?.intValue })
        for f in formats {
            guard let id = f["id"]?.intValue, !known.contains(id) else { continue }
            list.append(.object(["format": JSONValue(id), "name": f["name"] ?? .string(""), "score": JSONValue(0)]))
        }
        profile["formatItems"] = .array(list.sorted { ($0["name"]?.stringValue ?? "") < ($1["name"]?.stringValue ?? "") })
    }

    private func numberRow(_ title: String, key: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("", value: Binding(get: { profile[key]?.intValue ?? 0 }, set: { profile[key] = JSONValue($0) }), format: .number)
                .multilineTextAlignment(.trailing).frame(width: 80)
        }
    }
}

// MARK: - Custom formats

private struct CustomFormatsPane: View {
    let client: ArrClient
    @Environment(AppModel.self) private var app
    @State private var formats: [JSONValue] = []
    @State private var schema: [JSONValue] = []
    @State private var editing: QualityProfilesPane.EditBox?
    @State private var importing = false
    @State private var importText = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Custom formats score releases by title, source, codec, language, group…").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { importing = true } label: { Label("Import JSON", systemImage: "square.and.arrow.down") }
                    .help("Paste a custom format JSON, e.g. from TRaSH Guides")
                Button {
                    editing = .init(profile: .object(["name": .string("New Format"), "includeCustomFormatWhenRenaming": .bool(false), "specifications": .array([])]))
                } label: { Label("Add Format", systemImage: "plus") }.buttonStyle(.glassProminent)
            }
            .padding(Space.m)
            List(formats.indices, id: \.self) { i in
                let f = formats[i]
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(f["name"]?.stringValue ?? "").font(.body.weight(.medium))
                        FlowLayout(spacing: 4) {
                            ForEach(Array((f["specifications"]?.arrayValue ?? []).enumerated()), id: \.offset) { _, s in
                                Pill(text: (s["negate"]?.boolValue == true ? "not " : "") + (s["name"]?.stringValue ?? ""),
                                     color: s["required"]?.boolValue == true ? .orange : .secondary)
                            }
                        }
                    }
                    Spacer()
                    Button("Edit") { editing = .init(profile: f) }.buttonStyle(.glass).controlSize(.small)
                }
                .padding(.vertical, 3)
                .contextMenu {
                    Button("Edit…") { editing = .init(profile: f) }
                    Button("Clone…") { var c = f; c["id"] = nil; c["name"] = .string((f["name"]?.stringValue ?? "") + " (copy)"); editing = .init(profile: c) }
                    Button("Copy JSON") {
                        var c = f; c["id"] = nil
                        if let d = try? JSONCoding.encoder.encode(c) { copyToPasteboard(String(decoding: d, as: UTF8.self)) }
                    }
                    Divider()
                    Button("Delete", role: .destructive) {
                        guard let id = f["id"]?.intValue else { return }
                        app.run("Deleted \(f["name"]?.stringValue ?? "")") { try await client.deleteCustomFormat(id: id); await load() }
                    }
                }
            }
        }
        .task { await load() }
        .sheet(item: $editing) { box in
            CustomFormatEditor(format: box.profile, schema: schema) { saved in
                app.run("Saved \(saved["name"]?.stringValue ?? "")") { try await client.saveCustomFormat(saved); await load() }
            }
        }
        .sheet(isPresented: $importing) {
            VStack(alignment: .leading, spacing: Space.s) {
                Text("Import Custom Format").font(.title3.bold())
                Text("Paste the JSON of a custom format (TRaSH Guides “trash_id” fields are ignored).").foregroundStyle(.secondary)
                TextEditor(text: $importText).font(.callout.monospaced()).frame(minHeight: 260)
                HStack {
                    Spacer()
                    Button("Cancel") { importing = false }
                    Button("Import") {
                        guard let d = importText.data(using: .utf8), var f = try? JSONCoding.decoder.decode(JSONValue.self, from: d) else {
                            app.flash("That isn't valid JSON.", .error); return
                        }
                        f["id"] = nil; f["trash_id"] = nil; f["trash_scores"] = nil
                        importing = false; importText = ""
                        editing = .init(profile: f)
                    }
                    .buttonStyle(.glassProminent)
                }
            }
            .padding(Space.l).frame(width: 560)
        }
    }

    private func load() async {
        formats = ((try? await client.customFormats()) ?? []).sorted { ($0["name"]?.stringValue ?? "") < ($1["name"]?.stringValue ?? "") }
        if schema.isEmpty { schema = (try? await client.customFormatSchema()) ?? [] }
    }
}

private struct CustomFormatEditor: View {
    @State var format: JSONValue
    let schema: [JSONValue]
    let save: (JSONValue) -> Void
    @Environment(\.dismiss) private var dismiss

    private var specs: [JSONValue] { format["specifications"]?.arrayValue ?? [] }
    private func setSpecs(_ s: [JSONValue]) { format["specifications"] = .array(s) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    SchemaLabeled(title: "Name") {
                        TextField("", text: Binding(get: { format["name"]?.stringValue ?? "" }, set: { format["name"] = .string($0) }))
                    }
                    Toggle("Include in {Custom Formats} renaming token", isOn: Binding(get: { format["includeCustomFormatWhenRenaming"]?.boolValue ?? false },
                                                                                   set: { format["includeCustomFormatWhenRenaming"] = .bool($0) }))
                    HStack {
                        Text("Conditions").font(.headline)
                        Spacer()
                        Menu {
                            ForEach(schema.indices, id: \.self) { i in
                                Button(schema[i]["implementationName"]?.stringValue ?? "") {
                                    var s = schema[i]; s["name"] = .string(schema[i]["implementationName"]?.stringValue ?? "Condition")
                                    setSpecs(specs + [s])
                                }
                            }
                        } label: { Label("Add Condition", systemImage: "plus") }
                            .fixedSize()
                    }
                    Text("A release matches when every required condition matches and at least one condition of each other type matches.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(specs.indices, id: \.self) { i in
                        specCard(i)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .padding(Space.l)
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(format); dismiss() }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    .disabled((format["name"]?.stringValue ?? "").isEmpty || specs.isEmpty)
            }
            .padding(Space.m)
        }
        .frame(width: 600, height: 680)
    }

    private func specCard(_ i: Int) -> some View {
        let spec = ArrProvider(raw: specs[i])
        return VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                TextField("", text: Binding(get: { specs[i]["name"]?.stringValue ?? "" }, set: { v in var s = specs; s[i]["name"] = .string(v); setSpecs(s) }))
                    .font(.body.weight(.medium))
                Text(specs[i]["implementationName"]?.stringValue ?? "").font(.caption).foregroundStyle(.secondary)
                Button { var s = specs; s.remove(at: i); setSpecs(s) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
            }
            HStack(spacing: Space.l) {
                Toggle("Negate", isOn: Binding(get: { specs[i]["negate"]?.boolValue ?? false }, set: { v in var s = specs; s[i]["negate"] = .bool(v); setSpecs(s) }))
                Toggle("Required", isOn: Binding(get: { specs[i]["required"]?.boolValue ?? false }, set: { v in var s = specs; s[i]["required"] = .bool(v); setSpecs(s) }))
            }
            ForEach(spec.fields.filter { !$0.hidden }) { f in
                SchemaFieldView(field: f, value: Binding(get: { spec.value(f.name) ?? f.value }, set: { v in
                    var p = ArrProvider(raw: specs[i]); p.setValue(f.name, v)
                    var s = specs; s[i] = p.raw; setSpecs(s)
                }))
            }
        }
        .padding(Space.m)
        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
    }
}

// MARK: - Root folders

private struct RootFoldersPane: View {
    let client: ArrClient
    @Environment(AppModel.self) private var app
    @State private var folders: [ArrRootFolder] = []
    @State private var newPath = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("", text: $newPath, prompt: Text("Path on the server, e.g. /data/media/movies")).textFieldStyle(.roundedBorder)
                Button("Add Root Folder") {
                    let p = newPath.trimmingCharacters(in: .whitespaces)
                    app.run("Root folder added") { try await client.addRootFolder(path: p); newPath = ""; await load() }
                }
                .buttonStyle(.glassProminent).disabled(newPath.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(Space.m)
            List(folders) { f in
                HStack {
                    Image(systemName: f.accessible == false ? "exclamationmark.triangle.fill" : "folder.fill")
                        .foregroundStyle(f.accessible == false ? .orange : .accentColor)
                    Text(f.path).textSelection(.enabled)
                    Spacer()
                    if let free = f.freeSpace { Text("\(free.byteString) free").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    Button("Remove") { app.run("Root folder removed") { try await client.deleteRootFolder(id: f.id); await load() } }
                        .controlSize(.small)
                }
            }
        }
        .task { await load() }
    }

    private func load() async { folders = (try? await client.rootFolders()) ?? [] }
}

// MARK: - Blocklist

private struct BlocklistPane: View {
    let client: ArrClient
    @Environment(AppModel.self) private var app
    @State private var records: [JSONValue] = []
    @State private var total = 0
    @State private var selection = Set<Int>()
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(total) blocked release(s). Removing one lets it be grabbed again.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if !selection.isEmpty {
                    Button("Remove \(selection.count)") { remove(Array(selection)) }
                }
                Button("Clear All…", role: .destructive) { confirmClear = true }.disabled(total == 0)
            }
            .padding(Space.m)
            List(selection: $selection) {
                ForEach(records.indices, id: \.self) { i in
                    let r = records[i]
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r["sourceTitle"]?.stringValue ?? "").lineLimit(1)
                            HStack(spacing: 6) {
                                Text(r["quality"]?["quality"]?["name"]?.stringValue ?? "")
                                if let ind = r["indexer"]?.stringValue { Text("· \(ind)") }
                                if let msg = r["message"]?.stringValue, !msg.isEmpty { Text("· \(msg)") }
                            }
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if let d = r["date"]?.stringValue.flatMap({ try? Date($0, strategy: .iso8601) }) {
                            Text(Fmt.relative(d)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(r["id"]?.intValue ?? -1)
                    .contextMenu { Button("Remove from Blocklist") { if let id = r["id"]?.intValue { remove([id]) } } }
                }
            }
            .overlay { if records.isEmpty { ContentUnavailableView("Blocklist is empty", systemImage: "hand.raised") } }
        }
        .task { await load() }
        .confirmationDialog("Clear the whole blocklist?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) { app.run("Blocklist cleared") { try await client.clearBlocklist(); await load() } }
        } message: { Text("Previously failed releases may be grabbed again.") }
    }

    private func remove(_ ids: [Int]) {
        app.run("Removed \(ids.count) from the blocklist") { try await client.removeFromBlocklist(ids: ids); selection = []; await load() }
    }

    private func load() async {
        let r = try? await client.blocklist(page: 1, pageSize: 200)
        records = r?["records"]?.arrayValue ?? []
        total = r?["totalRecords"]?.intValue ?? records.count
    }
}

// MARK: - General configuration (generic JSON forms)

private struct GeneralConfigPane: View {
    let client: ArrClient
    let kind: ServiceKind
    @Environment(AppModel.self) private var app
    @State private var section = "host"
    @State private var config: JSONValue = .null
    @State private var original: JSONValue = .null
    @State private var examples: JSONValue = .null

    private var sections: [(String, String)] {
        kind == .prowlarr
            ? [("host", "General"), ("ui", "Interface"), ("downloadclient", "Downloads")]
            : [("host", "General"), ("naming", "Naming"), ("mediamanagement", "Media Management"), ("indexer", "Indexer Options"), ("downloadclient", "Download Handling"), ("ui", "Interface")]
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $section) { ForEach(sections, id: \.0) { Text($0.1).tag($0.0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button("Revert") { config = original }.disabled(config == original)
                Button("Save") {
                    let c = config
                    app.run("Settings saved") { try await client.setConfig(section, c); await load() }
                }
                .buttonStyle(.glassProminent).disabled(config == original)
            }
            .padding(Space.m)
            Form {
                if section == "naming", let obj = examples.objectValue, !obj.isEmpty {
                    SwiftUI.Section("Examples") {
                        ForEach(obj.keys.sorted(), id: \.self) { k in
                            LabeledContent(Self.label(k)) { Text(obj[k]?.stringValue ?? "").font(.caption.monospaced()).textSelection(.enabled) }
                        }
                    }
                }
                SwiftUI.Section {
                    ForEach(keys, id: \.self) { k in row(k) }
                }
            }
            .formStyle(.grouped)
            if section == "host" {
                Text("Changing the port, URL base or authentication can disconnect Pilothouse; update the connection in Settings afterwards.")
                    .font(.caption).foregroundStyle(.orange).padding(Space.s)
            }
        }
        .task(id: section) { await load() }
        .task(id: config) {
            guard section == "naming", config != .null else { return }
            try? await Task.sleep(for: .milliseconds(400))
            examples = (try? await client.namingExamples(config)) ?? .null
        }
    }

    private var keys: [String] {
        (config.objectValue ?? [:]).keys.filter { k in
            guard k != "id" else { return false }
            switch config[k] { case .bool, .number, .string, .null: return true; default: return false }
        }
        .sorted()
    }

    static func label(_ k: String) -> String {
        let w = k.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
        return w.prefix(1).uppercased() + w.dropFirst()
    }

    @ViewBuilder
    private func row(_ k: String) -> some View {
        let secret = k.localizedCaseInsensitiveContains("password") || k.localizedCaseInsensitiveContains("apikey") || k.localizedCaseInsensitiveContains("secret")
        switch config[k] {
        case .bool:
            Toggle(Self.label(k), isOn: Binding(get: { config[k]?.boolValue ?? false }, set: { config[k] = .bool($0) }))
        case .number:
            LabeledContent(Self.label(k)) {
                TextField("", value: Binding(get: { config[k]?.doubleValue ?? 0 }, set: { config[k] = .number($0) }), format: .number)
                    .multilineTextAlignment(.trailing).frame(width: 120)
            }
        default:
            if secret {
                LabeledContent(Self.label(k)) { SecureField("", text: Binding(get: { config[k]?.stringValue ?? "" }, set: { config[k] = .string($0) })).frame(maxWidth: 360) }
            } else {
                LabeledContent(Self.label(k)) {
                    TextField("", text: Binding(get: { config[k]?.stringValue ?? "" }, set: { config[k] = .string($0) }))
                        .frame(maxWidth: 360).font(k.lowercased().contains("format") ? .callout.monospaced() : .callout)
                }
            }
        }
    }

    private func load() async {
        examples = .null
        if let c = try? await client.config(section) { config = c; original = c } else { config = .null; original = .null }
    }
}

// MARK: - Backups & updates

private struct BackupsPane: View {
    let client: ArrClient
    @Environment(AppModel.self) private var app
    @State private var backups: [JSONValue] = []
    @State private var updates: [JSONValue] = []
    @State private var confirmRestore: JSONValue?

    var body: some View {
        Form {
            SwiftUI.Section {
                ForEach(backups.indices, id: \.self) { i in
                    let b = backups[i]
                    HStack {
                        Image(systemName: b["type"]?.stringValue == "scheduled" ? "clock.arrow.circlepath" : "externaldrive")
                        VStack(alignment: .leading) {
                            Text(b["name"]?.stringValue ?? "")
                            HStack {
                                Text((b["type"]?.stringValue ?? "").capitalized)
                                if let size = b["size"]?.doubleValue { Text("· \(Int64(size).byteString)") }
                                if let t = b["time"]?.stringValue.flatMap({ try? Date($0, strategy: .iso8601) }) { Text("· \(Fmt.relative(t))") }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let path = b["path"]?.stringValue, let base = client.http.baseURL {
                            Button("Download") { openWeb(base.absoluteString.trimmingSuffix("/") + path) }.controlSize(.small)
                        }
                        Button("Restore…") { confirmRestore = b }.controlSize(.small)
                        Button { if let id = b["id"]?.intValue { app.run("Backup deleted") { try await client.deleteBackup(id: id); await load() } } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                }
                if backups.isEmpty { Text("No backups yet.").foregroundStyle(.secondary) }
            } header: {
                HStack {
                    Text("Backups")
                    Spacer()
                    Button("Back Up Now") { app.run("Backup started") { try await client.createBackup(); try await Task.sleep(for: .seconds(3)); await load() } }
                }
            }
            SwiftUI.Section("Updates") {
                ForEach(updates.prefix(5).indices, id: \.self) { i in
                    let u = updates[i]
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(u["version"]?.stringValue ?? "").font(.body.monospacedDigit().weight(.medium))
                                if u["installed"]?.boolValue == true { Pill(text: "Installed", color: .green) }
                                else if u["installable"]?.boolValue == true { Pill(text: "Available", color: .blue) }
                            }
                            let changes = (u["changes"]?["new"]?.arrayValue ?? []) + (u["changes"]?["fixed"]?.arrayValue ?? [])
                            ForEach(Array(changes.prefix(4).enumerated()), id: \.offset) { _, c in
                                Text("• " + (c.stringValue ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        if u["installable"]?.boolValue == true && u["installed"]?.boolValue != true {
                            Button("Install") { app.run("Update started; the server will restart") { try await client.installUpdate() } }
                                .buttonStyle(.glassProminent).controlSize(.small)
                        }
                    }
                }
                if updates.isEmpty { Text("Update information isn't available (Docker installs update through their image).").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .task { await load() }
        .confirmationDialog("Restore “\(confirmRestore?["name"]?.stringValue ?? "")”?", isPresented: Binding(get: { confirmRestore != nil }, set: { if !$0 { confirmRestore = nil } })) {
            Button("Restore and Restart", role: .destructive) {
                guard let id = confirmRestore?["id"]?.intValue else { return }
                app.run("Restoring; the server will restart") { try await client.restoreBackup(id: id) }
            }
        } message: { Text("The current configuration and database are replaced by the backup.") }
    }

    private func load() async {
        backups = ((try? await client.backups())?.arrayValue ?? []).sorted { ($0["time"]?.stringValue ?? "") > ($1["time"]?.stringValue ?? "") }
        updates = (try? await client.updates())?.arrayValue ?? []
    }
}

private extension String {
    func trimmingSuffix(_ s: String) -> String { hasSuffix(s) ? String(dropLast(s.count)) : self }
}
