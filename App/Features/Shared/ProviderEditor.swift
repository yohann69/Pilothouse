import SwiftUI
import PilothouseKit
import PilothouseUI

extension AppModel {
    /// Deletes providers and offers an Undo that re-creates them from their saved definitions.
    func deleteProviders(_ client: ArrClient, _ resource: ArrResource, ids: [Int], reload: @escaping () async -> Void) {
        run {
            let saved = try await client.providers(resource).filter { ids.contains($0.id ?? -1) }
            if ids.count == 1 { try await client.delete(resource, id: ids[0]) } else { try await client.bulkDelete(resource, ids: ids) }
            await reload()
            let label = saved.count == 1 ? "Deleted \(saved[0].name)" : "Deleted \(saved.count) \(resource.title.lowercased())"
            self.flash(label, actionTitle: "Undo") {
                self.run("Restored") {
                    for p in saved { try await client.create(resource, p, forceSave: true) }
                    await reload()
                }
            }
        }
    }
}

/// Lists the providers of one Servarr resource (indexers, proxies, apps, download clients,
/// connections, import lists…) with add / edit / delete / test / bulk actions.
struct ProviderListView: View {
    let client: ArrClient
    let resource: ArrResource
    var extraColumns: Bool = false
    var onChange: () async -> Void = {}
    @Environment(AppModel.self) private var app
    @State private var providers: [ArrProvider] = []
    @State private var tags: [ArrTag] = []
    @State private var state: LoadState = .idle
    @State private var selection = Set<Int>()
    @State private var editing: EditTarget?
    @State private var showCatalog = false
    @State private var confirmDelete: [Int]?
    @State private var filter = ""

    struct EditTarget: Identifiable {
        let id = UUID()
        var provider: ArrProvider
        var isNew: Bool
    }

    private var rows: [ArrProvider] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        return providers.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || $0.implementationName.localizedCaseInsensitiveContains(q) }
            .sorted { ($0.priority ?? 25, $0.name.lowercased()) < ($1.priority ?? 25, $1.name.lowercased()) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.xs) {
                TextField("", text: $filter, prompt: Text("Filter \(resource.title.lowercased())"))
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                Spacer()
                if !selection.isEmpty {
                    Text("\(selection.count) selected").foregroundStyle(.secondary).font(.callout)
                    Button("Enable") { bulk(enable: true) }
                    Button("Disable") { bulk(enable: false) }
                    Button("Delete…", role: .destructive) { confirmDelete = Array(selection) }
                }
                Button { app.run("All \(resource.title.lowercased()) tested") { _ = try await client.testAll(resource); await reload() } } label: {
                    Label("Test All", systemImage: "checkmark.shield")
                }
                Button { showCatalog = true } label: { Label("Add \(resource.singular)", systemImage: "plus") }
                    .buttonStyle(.glassProminent)
            }
            .padding(Space.m)
            Divider()
            StateSwitch(state: state, isEmpty: providers.isEmpty && state != .loaded, retry: { Task { await reload() } }) {
                if providers.isEmpty {
                    ContentUnavailableView {
                        Label("No \(resource.title)", systemImage: "plus.circle")
                    } actions: {
                        Button("Add \(resource.singular)") { showCatalog = true }.buttonStyle(.glassProminent)
                    }
                } else {
                    List(selection: $selection) {
                        ForEach(rows, id: \.id) { p in
                            row(p).tag(p.id ?? -1)
                                .contextMenu { contextMenu(p) }
                        }
                    }
                    .contextMenu(forSelectionType: Int.self) { _ in } primaryAction: { ids in
                        if let id = ids.first, let p = providers.first(where: { $0.id == id }) { editing = EditTarget(provider: p, isNew: false) }
                    }
                }
            }
        }
        .task { await reload() }
        .sheet(isPresented: $showCatalog) {
            ProviderCatalogSheet(client: client, resource: resource) { template in
                showCatalog = false
                Task { try? await Task.sleep(for: .milliseconds(250)); editing = EditTarget(provider: template, isNew: true) }
            }
        }
        .sheet(item: $editing) { t in
            ProviderEditorSheet(client: client, resource: resource, provider: t.provider, isNew: t.isNew, tags: tags) {
                Task { await reload(); await onChange() }
            }
        }
        .confirmationDialog("Delete \(confirmDelete?.count ?? 0) \(resource.title.lowercased())?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                let ids = confirmDelete ?? []
                selection = []
                app.deleteProviders(client, resource, ids: ids) { await reload(); await onChange() }
            }
        } message: { Text("You can undo this for a few seconds.") }
    }

    private func row(_ p: ArrProvider) -> some View {
        HStack(spacing: Space.s) {
            Toggle("", isOn: Binding(get: { p.enable }, set: { v in
                var n = p; n.enable = v
                app.run(v ? "Enabled \(p.name)" : "Disabled \(p.name)") { _ = try await client.update(resource, n, forceSave: true); await reload(); await onChange() }
            }))
            .labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(.green)
            .opacity(p.raw["enable"] == nil ? 0 : 1)
            .frame(width: p.raw["enable"] == nil ? 0 : nil)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.body.weight(.medium))
                HStack(spacing: Space.xxs) {
                    Text(p.implementationName).foregroundStyle(.secondary)
                    if let proto = p.protocol { Pill(text: proto.capitalized, color: proto == "torrent" ? .green : .blue) }
                    if let privacy = p.privacy { Pill(text: privacy.capitalized, color: privacy == "private" ? .purple : privacy == "public" ? .teal : .orange) }
                    ForEach(tags.filter { p.tags.contains($0.id) }) { Pill(text: $0.label, color: .secondary, symbol: "tag") }
                }
                .font(.caption)
            }
            Spacer()
            if let pr = p.priority { Text("Priority \(pr)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            Button("Edit") { editing = EditTarget(provider: p, isNew: false) }.buttonStyle(.glass).controlSize(.small)
        }
        .padding(.vertical, 3)
        .opacity(p.enable ? 1 : 0.6)
    }

    @ViewBuilder
    private func contextMenu(_ p: ArrProvider) -> some View {
        Button("Edit…") { editing = EditTarget(provider: p, isNew: false) }
        Button("Test") { app.run("\(p.name) works") { try await client.test(resource, p) } }
        Button("Clone") {
            var c = p; c.raw["id"] = nil; c.name = p.name + " (copy)"
            editing = EditTarget(provider: c, isNew: true)
        }
        if let link = p.infoLink, let url = URL(string: link) { Link("Documentation", destination: url) }
        Divider()
        Button("Delete…", role: .destructive) { if let id = p.id { confirmDelete = [id] } }
    }

    private func bulk(enable: Bool) {
        let ids = Array(selection)
        app.run(enable ? "Enabled" : "Disabled") {
            if resource == .indexer { try await client.bulkEdit(resource, ids: ids, enable: enable) }
            else {
                for id in ids { if var p = providers.first(where: { $0.id == id }) { p.enable = enable; _ = try await client.update(resource, p, forceSave: true) } }
            }
            await reload(); await onChange()
        }
    }

    private func reload() async {
        if providers.isEmpty { state = .loading }
        do {
            async let p = client.providers(resource)
            async let t = client.tags()
            let (ps, ts) = try await (p, t)
            withAnimation(Motion.smooth) { providers = ps }
            tags = ts
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

/// Pick an implementation (or indexer definition) to add.
struct ProviderCatalogSheet: View {
    let client: ArrClient
    let resource: ArrResource
    let pick: (ArrProvider) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var schema: [ArrProvider] = []
    @State private var search = ""
    @State private var proto = "all"
    @State private var privacy = "all"
    @State private var language = "all"
    @State private var loading = true

    private var languages: [String] { Array(Set(schema.compactMap(\.language))).sorted() }

    private var items: [ArrProvider] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return schema.filter { p in
            (q.isEmpty || p.catalogName.localizedCaseInsensitiveContains(q) || p.implementationName.localizedCaseInsensitiveContains(q) || (p.description ?? "").localizedCaseInsensitiveContains(q))
            && (proto == "all" || p.protocol == proto)
            && (privacy == "all" || p.privacy == privacy)
            && (language == "all" || p.language == language)
        }
        .sorted { $0.catalogName.localizedCaseInsensitiveCompare($1.catalogName) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Add \(resource.singular)").font(.title2.bold())
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding([.horizontal, .top], Space.l)
            HStack(spacing: Space.xs) {
                TextField("", text: $search, prompt: Text("Search \(schema.count) \(resource == .indexer ? "indexers" : "types")"))
                    .textFieldStyle(.roundedBorder).frame(minWidth: 220)
                if resource == .indexer {
                    Picker("Protocol", selection: $proto) { Text("Any protocol").tag("all"); Text("Torrent").tag("torrent"); Text("Usenet").tag("usenet") }.fixedSize()
                    Picker("Privacy", selection: $privacy) { Text("Any privacy").tag("all"); Text("Public").tag("public"); Text("Semi-private").tag("semiPrivate"); Text("Private").tag("private") }.fixedSize()
                    Picker("Language", selection: $language) {
                        Text("Any language").tag("all")
                        ForEach(languages, id: \.self) { Text(Locale.current.localizedString(forIdentifier: $0) ?? $0).tag($0) }
                    }
                    .frame(maxWidth: 170)
                }
            }
            .labelsHidden()
            .padding(Space.l)
            Divider()
            List(items, id: \.catalogKey) { p in
                Button { pick(p) } label: {
                    HStack(alignment: .top, spacing: Space.s) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: Space.xxs) {
                                Text(p.catalogName).font(.body.weight(.semibold))
                                if p.catalogName != p.implementationName { Text(p.implementationName).font(.caption).foregroundStyle(.tertiary) }
                            }
                            if let d = p.description, !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        Spacer()
                        if let proto = p.protocol { Pill(text: proto.capitalized, color: proto == "torrent" ? .green : .blue) }
                        if let pr = p.privacy { Pill(text: pr.capitalized, color: pr == "private" ? .purple : pr == "public" ? .teal : .orange) }
                        if let l = p.language { Text(Locale.current.localizedString(forIdentifier: l) ?? l).font(.caption).foregroundStyle(.secondary).frame(width: 110, alignment: .trailing).lineLimit(1) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 2)
            }
            .overlay { if loading { ProgressView() } else if items.isEmpty { ContentUnavailableView.search(text: search) } }
        }
        .frame(width: 720, height: 600)
        .task {
            schema = (try? await client.schema(resource)) ?? []
            // Presets (e.g. "Newznab: NZBgeek") are offered as their own entries.
            schema += schema.flatMap { s in s.presets.map { var p = $0; p.raw["implementationName"] = .string(s.implementationName); return p } }
            loading = false
        }
    }
}

/// Edits any schema-driven provider: generic fields, flags, tags, test, save, delete.
struct ProviderEditorSheet: View {
    let client: ArrClient
    let resource: ArrResource
    @State var provider: ArrProvider
    let isNew: Bool
    let tags: [ArrTag]
    var saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var showAdvanced = false
    @State private var testing = false
    @State private var saving = false
    @State private var result: Result<String, Error>?
    @State private var offerForceSave = false
    @State private var selectedTags = Set<Int>()
    @State private var allTags: [ArrTag] = []
    @State private var confirmDelete = false
    @State private var appProfiles: [ArrAppProfile] = []

    /// Top-level boolean switches (onGrab, enableRss, includeHealthWarnings…) that the schema supports.
    private var flags: [String] {
        guard let obj = provider.raw.objectValue else { return [] }
        return obj.keys.filter { k in
            guard case .bool = obj[k]!, !k.hasPrefix("supports"), k != "enable", k != "redirect" || resource == .indexer else { return false }
            let supportKey = "supports" + k.prefix(1).uppercased() + k.dropFirst()
            if k.hasPrefix("on"), let s = obj[supportKey]?.boolValue { return s }
            return k.hasPrefix("on") || k.hasPrefix("enable") || k.hasPrefix("include") || k == "redirect"
        }.sorted()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.s) {
                Image(systemName: "puzzlepiece.extension").font(.title2).foregroundStyle(.tint)
                    .frame(width: 44, height: 44).glassEffect(.regular, in: .rect(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 2) {
                    Text(isNew ? "Add \(provider.catalogName)" : provider.name).font(.title3.bold()).lineLimit(1)
                    Text(provider.implementationName).foregroundStyle(.secondary)
                }
                Spacer()
                if provider.raw["enable"] != nil {
                    Toggle("Enabled", isOn: $provider.enable).toggleStyle(.switch)
                }
            }
            .padding(Space.l)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    if let d = provider.description, !d.isEmpty { Text(d).font(.callout).foregroundStyle(.secondary) }
                    labeled("Name") { TextField("", text: $provider.name) }
                    if provider.raw["priority"] != nil {
                        labeled("Priority", help: "Lower numbers are used first (1–50).") {
                            Stepper(value: Binding(get: { provider.priority ?? 25 }, set: { provider.priority = $0 }), in: 1...50) {
                                Text("\(provider.priority ?? 25)").monospacedDigit()
                            }
                        }
                    }
                    if provider.raw["appProfileId"] != nil, !appProfiles.isEmpty {
                        labeled("Sync Profile", help: "Which searches linked apps may run through this indexer.") {
                            Picker("", selection: Binding(get: { provider["appProfileId"]?.intValue ?? 0 }, set: { provider["appProfileId"] = JSONValue($0) })) {
                                ForEach(appProfiles) { Text($0.name).tag($0.id) }
                            }
                            .labelsHidden().fixedSize()
                        }
                    }
                    if provider.raw["syncLevel"] != nil {
                        labeled("Sync Level") {
                            Picker("", selection: Binding(get: { provider["syncLevel"]?.stringValue ?? "fullSync" }, set: { provider["syncLevel"] = .string($0) })) {
                                Text("Disabled").tag("disabled"); Text("Add and Remove Only").tag("addOnly"); Text("Full Sync").tag("fullSync")
                            }
                            .labelsHidden()
                        }
                    }
                    ForEach(provider.fields.filter { !$0.hidden && (showAdvanced || !$0.advanced) }) { f in
                        fieldView(f)
                    }
                    if !flags.isEmpty {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("Triggers & Options").font(.callout.weight(.medium))
                            ForEach(flags, id: \.self) { k in
                                Toggle(flagLabel(k), isOn: Binding(get: { provider[k]?.boolValue ?? false }, set: { provider[k] = .bool($0) }))
                            }
                        }
                    }
                    if provider.raw["tags"] != nil {
                        labeled("Tags", help: "Only items with a matching tag use this \(resource.singular.lowercased()). Leave empty to apply everywhere.") {
                            TagPicker(all: allTags, selected: $selectedTags) { label in
                                try? await client.createTag(label).also { t in allTags.append(t) }
                            }
                        }
                    }
                    if provider.fields.contains(where: \.advanced) {
                        Toggle("Show advanced settings", isOn: $showAdvanced.animation(Motion.smooth))
                    }
                    if let result {
                        Group {
                            switch result {
                            case .success(let s): Label(s, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            case .failure(let e): Label(e.localizedDescription, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(Space.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
                    }
                }
                .textFieldStyle(.roundedBorder)
                .padding(Space.l)
            }
            Divider()
            HStack {
                if !isNew {
                    Button("Delete…", role: .destructive) { confirmDelete = true }
                }
                Button { test() } label: { if testing { ProgressView().controlSize(.small) } else { Label("Test", systemImage: "bolt.horizontal") } }
                    .buttonStyle(.glass).disabled(testing)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if offerForceSave {
                    Button("Save Anyway") { save(force: true) }.buttonStyle(.glass)
                }
                Button { save(force: false) } label: { if saving { ProgressView().controlSize(.small) } else { Text("Save") } }
                    .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction).disabled(saving || provider.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(Space.m)
        }
        .frame(width: 600, height: 640)
        .task {
            allTags = (try? await client.tags()) ?? tags
            selectedTags = Set(provider.tags)
            if isNew, (provider.raw["name"]?.stringValue ?? "").isEmpty { provider.name = provider.catalogName }
            if isNew, let base = provider.fields.first(where: { $0.name == "baseUrl" }), (provider.value("baseUrl") ?? .null).isNull, let first = base.options.first {
                provider.setValue("baseUrl", first.value)
            }
            if let p = client as? ProwlarrClient, provider.raw["appProfileId"] != nil {
                appProfiles = (try? await p.appProfiles()) ?? []
                if (provider["appProfileId"]?.intValue ?? 0) == 0, let first = appProfiles.first { provider["appProfileId"] = JSONValue(first.id) }
            }
        }
        .confirmationDialog("Delete “\(provider.name)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                guard let id = provider.id else { return }
                app.deleteProviders(client, resource, ids: [id]) { saved() }
                dismiss()
            }
        }
    }

    static func richText(_ html: String) -> AttributedString { richHelpText(html) }


    private func flagLabel(_ k: String) -> String {
        var s = k
        for p in ["on", "enable", "include"] where s.hasPrefix(p) && s.count > p.count { s = String(s.dropFirst(p.count)); break }
        let words = s.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        let prefix = k.hasPrefix("on") ? "On " : k.hasPrefix("enable") ? "Enable " : k.hasPrefix("include") ? "Include " : ""
        return prefix + words.prefix(1).uppercased() + words.dropFirst().lowercased()
    }

    private func labeled<C: View>(_ title: String, help: String? = nil, @ViewBuilder _ c: () -> C) -> some View {
        let v = c()
        return SchemaLabeled(title: title, help: help) { v }
    }

    private func fieldView(_ f: ArrField) -> some View {
        SchemaFieldView(field: f, value: Binding(get: { provider.value(f.name) ?? f.value }, set: { provider.setValue(f.name, $0) }),
                        webUI: client.http.baseURL)
    }

    private func test() {
        testing = true
        result = nil
        var p = provider
        p.tags = Array(selectedTags)
        Task {
            do { try await client.test(resource, p); result = .success("Test passed") } catch { result = .failure(error) }
            testing = false
        }
    }

    private func save(force: Bool) {
        saving = true
        var p = provider
        p.tags = Array(selectedTags)
        Task {
            do {
                if isNew { _ = try await client.create(resource, p, forceSave: force) } else { _ = try await client.update(resource, p, forceSave: force) }
                app.flash("Saved \(p.name)")
                saved()
                dismiss()
            } catch {
                result = .failure(error)
                offerForceSave = true
            }
            saving = false
        }
    }
}

/// Servarr help texts embed small HTML snippets: keep links, drop the other tags.
func richHelpText(_ html: String) -> AttributedString {
    var md = html.replacingOccurrences(of: "<a[^>]*href=\"([^\"]+)\"[^>]*>(.*?)</a>", with: "[$2]($1)", options: .regularExpression)
    md = md.replacingOccurrences(of: "<br ?/?>", with: "\n", options: .regularExpression)
    md = md.replacingOccurrences(of: "<b>(.*?)</b>", with: "**$1**", options: .regularExpression)
    md = md.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    return (try? AttributedString(markdown: md, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(md)
}

struct SchemaLabeled<C: View>: View {
    let title: String
    var help: String? = nil
    @ViewBuilder let content: () -> C
    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(title).font(.callout.weight(.medium))
            content()
            if let help { Text(richHelpText(help)).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Renders one schema field (Servarr `fields[]`) as the right control.
struct SchemaFieldView: View {
    let field: ArrField
    @Binding var value: JSONValue
    var webUI: URL?

    var body: some View {
        let f = field
        let binding = $value
        switch f.type {
        case "checkbox":
            VStack(alignment: .leading, spacing: 2) {
                Toggle(f.label, isOn: Binding(get: { binding.wrappedValue.boolValue ?? false }, set: { binding.wrappedValue = .bool($0) }))
                if let h = f.helpText { Text(richHelpText(h)).font(.caption).foregroundStyle(.secondary) }
            }
        case "select":
            SchemaLabeled(title: f.label, help: f.helpText) {
                Picker("", selection: Binding(get: { binding.wrappedValue.stringValue ?? "" }, set: { v in
                    binding.wrappedValue = f.options.first { $0.id == v }?.value ?? .string(v)
                })) {
                    if binding.wrappedValue.isNull { Text("Choose…").tag("") }
                    ForEach(f.options) { o in Text(o.name).tag(o.id).help(o.hint ?? "") }
                }
                .labelsHidden()
            }
        case "number":
            SchemaLabeled(title: f.label + (f.unit.map { " (\($0))" } ?? ""), help: f.helpText) {
                TextField("", text: Binding(get: { binding.wrappedValue.isNull ? "" : (binding.wrappedValue.stringValue ?? "") }, set: { s in
                    let t = s.trimmingCharacters(in: .whitespaces)
                    if t.isEmpty { binding.wrappedValue = .null } else if let d = Double(t.replacingOccurrences(of: ",", with: ".")) { binding.wrappedValue = .number(f.isFloat ? d : d.rounded()) }
                }))
                .frame(maxWidth: 160)
            }
        case _ where f.isSecret:
            SchemaLabeled(title: f.label, help: f.helpText) {
                SecureField("", text: Binding(get: { binding.wrappedValue.stringValue ?? "" }, set: { binding.wrappedValue = .string($0) }))
            }
        case "tag":
            SchemaLabeled(title: f.label, help: (f.helpText.map { $0 + " " } ?? "") + "Separate values with commas.") {
                TextField("", text: Binding(get: { (binding.wrappedValue.arrayValue ?? []).compactMap(\.stringValue).joined(separator: ", ") }, set: { s in
                    binding.wrappedValue = .array(s.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) }.filter { $0.stringValue?.isEmpty == false })
                }))
            }
        case "info":
            if let h = f.helpText ?? f.value.stringValue {
                Label { Text(richHelpText(h)) } icon: { Image(systemName: "info.circle") }
                    .font(.callout).foregroundStyle(.secondary).tint(.accentColor)
            }
        case "oAuth", "device", "cardigannCaptcha", "keyValueList", "playlist":
            SchemaLabeled(title: f.label, help: f.helpText) {
                HStack {
                    Text("This setting needs the service's web interface.").foregroundStyle(.secondary)
                    if let base = webUI { Button("Open Web UI") { openWeb(base.absoluteString) }.buttonStyle(.link) }
                }
            }
        default: // textbox, url, path, filePath
            SchemaLabeled(title: f.label, help: f.helpText) {
                TextField("", text: Binding(get: { binding.wrappedValue.stringValue ?? "" }, set: { binding.wrappedValue = .string($0) }))
            }
        }
    }

}
