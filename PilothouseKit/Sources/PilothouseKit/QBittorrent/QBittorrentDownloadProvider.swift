import Foundation

/// qBittorrent behind the download-client family contract.
public struct QBittorrentDownloadProvider: DownloadClientProvider {
    public let client: QBittorrentClient
    public var kind: ServiceKind { .qbittorrent }
    public var capabilities: DLCapabilities {
        [.pauseResume, .pauseAll, .deleteWithData, .recheck, .reannounce, .categories, .tags, .queueOrder, .perItemLimits,
         .globalLimits, .alternativeSpeeds, .files, .filePriority, .move, .rename, .addURL, .addFile, .trackers, .rss]
    }

    public init(client: QBittorrentClient) { self.client = client }
    public init(config: ServiceConfig) { client = QBittorrentClient(config: config) }

    public static func state(_ s: String) -> DLState {
        switch s {
        case "downloading", "forcedDL", "metaDL", "forcedMetaDL": .downloading
        case "stalledDL": .stalled
        case "uploading", "forcedUP", "stalledUP": .seeding
        case "pausedDL", "stoppedDL": .paused
        case "pausedUP", "stoppedUP": .completed
        case "queuedDL", "queuedUP": .queued
        case "checkingDL", "checkingUP", "checkingResumeData", "allocating": .checking
        case "moving": .moving
        case "error", "missingFiles": .error
        default: .unknown
        }
    }

    public static func item(_ t: QBTorrent) -> DLItem {
        DLItem(id: t.hash, name: t.name, protocol: .torrent, state: state(t.state), rawState: t.state, progress: t.progress,
               size: t.size, downloaded: t.downloaded, uploaded: t.uploaded, downloadSpeed: t.dlspeed, uploadSpeed: t.upspeed,
               eta: t.eta >= 8_640_000 || t.eta < 0 ? nil : TimeInterval(t.eta), ratio: t.ratio, seeds: t.numSeeds, peers: t.numLeechs,
               category: t.category.isEmpty ? nil : t.category, tags: t.tags, savePath: t.savePath, addedAt: t.addedOn,
               completedAt: t.completionOn, queuePosition: t.priority > 0 ? t.priority : nil,
               errorMessage: t.state == "missingFiles" ? "Files are missing" : nil,
               tracker: t.tracker.isEmpty ? nil : t.tracker, infoHash: t.hash.uppercased())
    }

    public func items() async throws -> [DLItem] { try await client.sync().torrents.map(Self.item) }

    public func transferInfo() async throws -> DLTransferInfo {
        let s = try await client.sync().server
        var version = await client.appVersion
        if version == nil { version = try? await client.version() }
        return DLTransferInfo(downloadSpeed: s.dlSpeed, uploadSpeed: s.upSpeed,
                              downloadLimit: s.dlRateLimit > 0 ? s.dlRateLimit : nil, uploadLimit: s.upRateLimit > 0 ? s.upRateLimit : nil,
                              alternativeSpeedsEnabled: s.useAltSpeedLimits, freeSpace: s.freeSpaceOnDisk,
                              version: version)
    }

    public func categories() async throws -> [String] { try await client.sync().categories.map(\.name).sorted() }

    public func pause(_ ids: [String]) async throws { try await client.pause(ids) }
    public func resume(_ ids: [String]) async throws { try await client.resume(ids) }
    public func delete(_ ids: [String], deleteData: Bool) async throws { try await client.delete(ids, deleteFiles: deleteData) }
    public func pauseAll() async throws { try await client.pause(["all"]) }
    public func resumeAll() async throws { try await client.resume(["all"]) }

    private func qbOptions(_ o: DLAddOptions) -> QBAddOptions {
        var q = QBAddOptions()
        q.category = o.category; q.tags = o.tags; q.savePath = o.savePath; q.paused = o.paused
        return q
    }
    public func add(url: String, options: DLAddOptions) async throws { try await client.add(urls: [url], options: qbOptions(options)) }
    public func add(file: Data, filename: String, options: DLAddOptions) async throws {
        try await client.add(urls: [], torrentFiles: [(filename, file)], options: qbOptions(options))
    }

    public func setCategory(_ ids: [String], category: String?) async throws { try await client.setCategory(ids, category ?? "") }
    public func setTags(_ ids: [String], add: [String], remove: [String]) async throws {
        if !add.isEmpty { try await client.addTags(ids, add) }
        if !remove.isEmpty { try await client.removeTags(ids, remove) }
    }
    public func moveInQueue(_ ids: [String], toTop: Bool) async throws { try await client.move(ids, toTop ? .top : .bottom) }
    public func setLimits(_ ids: [String], download: Int?, upload: Int?) async throws {
        try await client.setDownloadLimit(ids, download ?? 0)
        try await client.setUploadLimit(ids, upload ?? 0)
    }
    public func setGlobalLimits(download: Int?, upload: Int?) async throws {
        try await client.setGlobalDownloadLimit(download ?? 0)
        try await client.setGlobalUploadLimit(upload ?? 0)
    }
    public func setAlternativeSpeeds(_ on: Bool) async throws {
        if try await client.altSpeedEnabled() != on { try await client.toggleAltSpeed() }
    }
    public func recheck(_ ids: [String]) async throws { try await client.recheck(ids) }
    public func reannounce(_ ids: [String]) async throws { try await client.reannounce(ids) }
    public func move(_ ids: [String], to path: String) async throws { try await client.setLocation(ids, path) }
    public func rename(_ id: String, to name: String) async throws { try await client.rename(id, name) }

    public func files(_ id: String) async throws -> [DLFile] {
        try await client.files(id).enumerated().map { i, f in
            DLFile(id: f.index ?? i, path: f.name, size: f.size, progress: f.progress,
                   priority: f.priority == 0 ? -1 : f.priority == 7 ? 2 : f.priority == 6 ? 1 : 0)
        }
    }
    public func setFilePriority(_ id: String, files: [Int], priority: Int) async throws {
        let qb = switch priority { case ..<0: 0; case 1: 6; case 2...: 7; default: 1 }
        try await client.setFilePriority(id, ids: files, priority: qb)
    }
}
