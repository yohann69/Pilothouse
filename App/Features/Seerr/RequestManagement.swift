import SwiftUI
import PilothouseKit
import PilothouseUI

/// Edit an existing request (before or after approval): seasons, 4K, server, quality profile, root folder.
struct RequestEditSheet: View {
    let store: SeerrStore
    let request: SeerrRequest
    var done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var details: SeerrMediaDetails?
    @State private var seasons = Set<Int>()
    @State private var is4k = false
    @State private var servers: [SeerrServiceServer] = []
    @State private var serverId: Int?
    @State private var service: SeerrServiceDetails?
    @State private var profileId: Int?
    @State private var rootFolder: String?
    @State private var sending = false
    @State private var ready = false

    private var isMovie: Bool { request.isMovie }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.s) {
                RemoteImage([SeerrClient.imageURL(details?.posterPath, size: "w185")], pixelWidth: 200, symbol: isMovie ? "film" : "tv")
                    .frame(width: 60, height: 90).clipShape(.rect(cornerRadius: Radius.thumbnail))
                VStack(alignment: .leading) {
                    Text("Edit Request #\(request.id)").font(.caption).foregroundStyle(.secondary)
                    Text(details?.displayTitle ?? "…").font(.title2.bold())
                    if let st = request.status { Pill(text: st.label, color: st.color, symbol: "tray") }
                }
            }
            .padding()
            Form {
                if !isMovie, let details {
                    SwiftUI.Section {
                        ForEach(details.requestableSeasons) { s in
                            Toggle(isOn: Binding(get: { seasons.contains(s.seasonNumber) }, set: { on in
                                if on { seasons.insert(s.seasonNumber) } else { seasons.remove(s.seasonNumber) }
                            })) {
                                HStack {
                                    Text(s.name ?? "Season \(s.seasonNumber)")
                                    Text("\(s.episodeCount ?? 0) eps").foregroundStyle(.secondary).font(.caption)
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text("Seasons")
                            Spacer()
                            Button("Select All") { seasons = Set(details.requestableSeasons.map(\.seasonNumber)) }.buttonStyle(.link)
                        }
                    }
                }
                SwiftUI.Section("Options") {
                    if servers.contains(where: \.is4k) { Toggle("4K", isOn: $is4k) }
                    Picker("Server", selection: $serverId) {
                        ForEach(servers.filter { $0.is4k == is4k }) { s in Text(s.name + (s.isDefault ? " (default)" : "")).tag(Optional(s.id)) }
                    }
                    if let service {
                        Picker("Quality Profile", selection: $profileId) {
                            ForEach(service.profiles) { Text($0.name).tag(Optional($0.id)) }
                        }
                        Picker("Root Folder", selection: $rootFolder) {
                            ForEach(service.rootFolders) { f in Text("\(f.path) (\(Fmt.bytes(f.freeSpace)) free)").tag(Optional(f.path)) }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button { save() } label: {
                    if sending { ProgressView().controlSize(.small) } else { Label("Save", systemImage: "checkmark") }
                }
                .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                .disabled(sending || !ready || (!isMovie && seasons.isEmpty))
            }
            .padding()
        }
        .frame(width: 520, height: isMovie ? 440 : 620)
        .task { await load() }
        .onChange(of: is4k) { if ready { selectDefaultServer() } }
        .onChange(of: serverId) { Task { await loadService(keepSelection: !ready) } }
    }

    private func load() async {
        is4k = request.is4k ?? false
        seasons = Set((request.seasons ?? []).map(\.seasonNumber))
        if let tmdb = request.tmdbId { details = await store.details(tmdbId: tmdb, isMovie: isMovie) }
        servers = (try? await (isMovie ? store.client.radarrServers() : store.client.sonarrServers())) ?? []
        // Start from what the request targets today; fall back to the default server for its 4K flag.
        if let id = request.serverId, servers.contains(where: { $0.id == id && $0.is4k == is4k }) {
            serverId = id
            await loadService(keepSelection: true)
        } else {
            selectDefaultServer()
        }
        ready = true
    }

    private func selectDefaultServer() {
        let candidates = servers.filter { $0.is4k == is4k }
        serverId = (candidates.first { $0.isDefault } ?? candidates.first)?.id
    }

    private func loadService(keepSelection: Bool) async {
        guard let serverId else { service = nil; return }
        service = try? await store.client.serviceDetails(isMovie: isMovie, serverId: serverId)
        let server = servers.first { $0.id == serverId }
        let profiles = service?.profiles.map(\.id) ?? []
        let folders = service?.rootFolders.map(\.path) ?? []
        if keepSelection, let p = request.profileId, profiles.contains(p) { profileId = p }
        else { profileId = server?.activeProfileId ?? profiles.first }
        if keepSelection, let f = request.rootFolder, folders.contains(f) { rootFolder = f }
        else { rootFolder = server?.activeDirectory ?? folders.first }
    }

    private func save() {
        sending = true
        let s = seasons.sorted()
        Task {
            do {
                try await store.client.updateRequest(id: request.id, isMovie: isMovie, seasons: s, is4k: is4k,
                                                     serverId: serverId, profileId: profileId, rootFolder: rootFolder)
                app.flash("Request updated")
                done()
                dismiss()
            } catch {
                app.flash(error.localizedDescription, .error)
            }
            sending = false
        }
    }
}

// MARK: - Board (VIZ-6)

/// The four lanes of the request board, in the order a request travels.
enum RequestLane: String, CaseIterable, Identifiable {
    case pending, approved, processing, available
    var id: String { rawValue }
    var label: String {
        switch self {
        case .pending: "Pending"
        case .approved: "Approved"
        case .processing: "Processing"
        case .available: "Available"
        }
    }
    var symbol: String {
        switch self {
        case .pending: "clock"
        case .approved: "checkmark.circle"
        case .processing: "arrow.down.circle"
        case .available: "checkmark.seal"
        }
    }
    var tint: Color {
        switch self {
        case .pending: .orange
        case .approved: .blue
        case .processing: .indigo
        case .available: .green
        }
    }

    /// Where a request sits; declined and failed requests aren't on the board.
    static func of(_ r: SeerrRequest) -> RequestLane? {
        let media = r.is4k == true ? r.media?.status4k : r.media?.status
        switch r.status {
        case .pending: return .pending
        case .completed: return .available
        case .approved:
            if media == .available || media == .partiallyAvailable { return .available }
            if !(r.media?.downloadStatus ?? []).isEmpty { return .processing }
            return .approved
        default: return nil
        }
    }
}

struct RequestBoard: View {
    let store: SeerrStore
    let requests: [SeerrRequest]
    var changed: () -> Void
    @Environment(AppModel.self) private var app
    @State private var target: String?

    var body: some View {
        HStack(alignment: .top, spacing: Space.s) {
            ForEach(RequestLane.allCases) { lane in
                let items = requests.filter { RequestLane.of($0) == lane }
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack {
                        Label(lane.label, systemImage: lane.symbol).font(.headline).foregroundStyle(lane.tint)
                        Spacer()
                        Text("\(items.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, Space.xs)
                    ScrollView {
                        LazyVStack(spacing: Space.xs) {
                            ForEach(items) { r in
                                BoardCard(store: store, request: r)
                                    .draggable(String(r.id)) { BoardCard(store: store, request: r).frame(width: 220) }
                            }
                        }
                        .padding(Space.xxs)
                    }
                }
                .padding(Space.xs)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .glassEffect(target == lane.rawValue ? .regular.tint(lane.tint.opacity(0.25)) : .regular, in: .rect(cornerRadius: Radius.card))
                .dropDestination(for: String.self) { ids, _ in drop(ids, on: lane) } isTargeted: { target = $0 ? lane.rawValue : (target == lane.rawValue ? nil : target) }
            }
            declineZone
        }
        .padding(Space.m)
    }

    private var declineZone: some View {
        VStack(spacing: Space.xs) {
            Image(systemName: "xmark.circle").font(.title)
            Text("Drop to Decline").font(.caption.weight(.semibold)).multilineTextAlignment(.center)
        }
        .foregroundStyle(.red)
        .frame(width: 110)
        .frame(maxHeight: .infinity)
        .glassEffect(target == "declined" ? .regular.tint(.red.opacity(0.3)) : .regular, in: .rect(cornerRadius: Radius.card))
        .dropDestination(for: String.self) { ids, _ in drop(ids, declined: true) } isTargeted: { target = $0 ? "declined" : (target == "declined" ? nil : target) }
        .help("Drag a pending request here to decline it")
    }

    private func drop(_ ids: [String], on lane: RequestLane? = nil, declined: Bool = false) -> Bool {
        let pending = ids.compactMap(Int.init).compactMap { id in requests.first { $0.id == id && $0.status == .pending } }
        guard !pending.isEmpty, declined || lane == .approved else {
            if !ids.isEmpty { app.flash(declined || lane == .approved ? "Only pending requests can be moved" : "Drop on Approved to approve, or on Decline", .error) }
            return false
        }
        app.run(declined ? "Request declined" : "Request approved") {
            for r in pending {
                if declined { try await store.client.decline(requestId: r.id) } else { try await store.client.approve(requestId: r.id) }
            }
            changed()
            await store.loadBasics()
        }
        return true
    }
}

/// Compact poster card for the board.
struct BoardCard: View {
    let store: SeerrStore
    let request: SeerrRequest
    @State private var details: SeerrMediaDetails?

    var body: some View {
        HStack(spacing: Space.xs) {
            RemoteImage([SeerrClient.imageURL(details?.posterPath, size: "w185")], pixelWidth: 120, symbol: request.isMovie ? "film" : "tv")
                .frame(width: 44, height: 66).clipShape(.rect(cornerRadius: Radius.chip))
            VStack(alignment: .leading, spacing: 3) {
                Text(details?.displayTitle ?? "Loading…").font(.callout.weight(.semibold)).lineLimit(2)
                HStack(spacing: 4) {
                    Pill(text: request.isMovie ? "Movie" : "Series", color: request.isMovie ? .yellow : .cyan)
                    if request.is4k == true { Pill(text: "4K", color: .purple) }
                }
                Text(request.requestedBy?.name ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                if let dl = request.media?.downloadStatus?.first, let size = dl.size, size > 0 {
                    ProgressView(value: Double(size - (dl.sizeLeft ?? 0)) / Double(size)).controlSize(.mini)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Space.xs)
        .background(.background.secondary, in: .rect(cornerRadius: Radius.thumbnail))
        .contentShape(.rect)
        .task(id: request.id) {
            if let tmdb = request.tmdbId { details = await store.details(tmdbId: tmdb, isMovie: request.isMovie) }
        }
    }
}
