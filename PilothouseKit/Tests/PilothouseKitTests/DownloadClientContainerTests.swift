import Foundation
import Testing
@testable import PilothouseKit

/// Full round trips against throwaway download-client containers started by
/// `Scripts/ci/bootstrap-services.sh` (same gating and variables as `ContainerIntegrationTests`:
/// `PILOTHOUSE_CI_CONTAINERS=1` plus `PILOTHOUSE_CI_<SERVICE>_URL` and credentials).
///
/// Nothing is downloaded from the internet: torrents are generated locally with a dead local
/// tracker, and usenet jobs reference articles that don't exist (no news server is configured).
/// Every test removes what it added.
@Suite("Download client container integration", .serialized, .enabled(if: ContainerCI.enabled))
struct DownloadClientContainerTests {
    // MARK: Torrents

    @Test(.enabled(if: ContainerCI.has(.transmission)))
    func transmission() async throws {
        let info = try await ContainerCI.connect(.transmission)
        #expect(info.product == "Transmission")
        try await TorrentRoundTrip(provider: TransmissionDownloadProvider(config: ContainerCI.config(.transmission)),
                                   movePath: "/tmp/pilothouse-ci-moved").run()
    }

    @Test(.enabled(if: ContainerCI.has(.deluge)))
    func deluge() async throws {
        let info = try await ContainerCI.connect(.deluge)
        #expect(info.product == "Deluge")
        let p = DelugeDownloadProvider(config: ContainerCI.config(.deluge))
        // Without the Label plugin, labels are absent rather than failing.
        if try await !p.labelPluginEnabled() {
            #expect(try await p.categories().isEmpty)
            await #expect(throws: DLError.self) { try await p.setCategory(["0000000000000000000000000000000000000000"], category: "x") }
            try await p.client.call("core.enable_plugin", ["Label"])
            try await eventually("Label plugin enabled") { try await p.labelPluginEnabled() }
        }
        try await TorrentRoundTrip(provider: p, movePath: "/tmp/pilothouse-ci-moved").run()
    }

    @Test(.enabled(if: ContainerCI.has(.rtorrent)))
    func rtorrent() async throws {
        let info = try await ContainerCI.connect(.rtorrent)
        #expect(info.product == "rTorrent")
        let p = RTorrentDownloadProvider(config: ContainerCI.config(.rtorrent))
        try await TorrentRoundTrip(provider: p, movePath: nil).run()

        // rTorrent can't delete data natively: check the guarded `rm -rf` really removes the content.
        let fixture = DLFixtures.torrent()
        try await p.add(file: fixture.data, filename: fixture.name + ".torrent", options: DLAddOptions())
        let id = fixture.infoHash
        try await eventually("rTorrent: torrent open") { try await p.client.call("d.is_open", [.string(id)]).intValue == 1 }
        let dir = try await p.client.call("d.directory", [.string(id)]).stringValue ?? ""
        func exists() async throws -> Bool {
            let out = try await p.client.call("execute.capture_nothrow", ["", "sh", "-c", .string("test -e \"$1\" && echo yes || echo no"), "sh", .string(dir)])
            return out.stringValue?.contains("yes") == true
        }
        try await eventually("rTorrent: content folder created") { try await exists() }
        try await p.delete([id], deleteData: true)
        try await eventually("rTorrent: content folder removed") { try await !exists() }
        #expect(try await p.items().allSatisfy { $0.infoHash != id })
    }

    // MARK: Usenet

    @Test(.enabled(if: ContainerCI.has(.sabnzbd)))
    func sabnzbd() async throws {
        let info = try await ContainerCI.connect(.sabnzbd)
        #expect(info.product == "SABnzbd")
        // SAB fetches the URL from inside its container, where its own web server answers 404.
        try await UsenetRoundTrip(provider: SABnzbdDownloadProvider(config: ContainerCI.config(.sabnzbd)),
                                  missingURLBase: "http://127.0.0.1:8080").run()
    }

    @Test(.enabled(if: ContainerCI.has(.nzbget)))
    func nzbget() async throws {
        let info = try await ContainerCI.connect(.nzbget)
        #expect(info.product == "NZBGet")
        // NZBGet's own web server (inside the container) refuses the unauthenticated fetch.
        try await UsenetRoundTrip(provider: NZBGetDownloadProvider(config: ContainerCI.config(.nzbget)),
                                  missingURLBase: "http://127.0.0.1:6789").run()
    }
}

#if canImport(Darwin)
// Discovery is used by the macOS app only; its URLSession requests hang under swift-corelibs-foundation
// in this test (seen on Linux with Swift 6.2), which would stall the Linux CI job.
extension DownloadClientContainerTests {
    /// Network discovery recognises each running client (rTorrent has no GET fingerprint).
    @Test(.enabled(if: ContainerCI.enabled))
    func discoveryFingerprints() async throws {
        for kind in [ServiceKind.transmission, .deluge, .sabnzbd, .nzbget] where ContainerCI.has(kind) {
            let url = try #require(URL(string: ContainerCI.config(kind).url))
            let found = await NetworkScanner.fingerprint(host: url.host() ?? "", port: url.port ?? 80, kinds: [kind])
            #expect(found.first?.kind == kind, "\(kind.displayName) not recognised at \(url)")
        }
    }
}
#endif

// MARK: - Helpers

/// Polls `condition` until it holds (or fails the test after `timeout`).
func eventually(_ what: String, timeout: Double = 30, _ condition: () async throws -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    var lastError: Error?
    while Date() < deadline {
        do {
            if try await condition() { return }
        } catch { lastError = error }
        try await Task.sleep(for: .milliseconds(400))
    }
    Issue.record("Timed out waiting for: \(what)\(lastError.map { " (last error: \($0))" } ?? "")")
    throw CancellationError()
}

/// Exercises every action a torrent provider declares in `capabilities`.
struct TorrentRoundTrip {
    let provider: any DownloadClientProvider
    let movePath: String?

    func item(_ hash: String) async throws -> DLItem? {
        try await provider.items().first { $0.infoHash == hash }
    }

    func waitFor(_ hash: String, _ what: String, _ check: @escaping (DLItem) -> Bool) async throws {
        try await eventually("\(provider.kind.displayName): \(what)") {
            guard let i = try await item(hash) else { return false }
            return check(i)
        }
    }

    func run() async throws {
        let fixture = DLFixtures.torrent()
        let magnet = DLFixtures.magnet()
        do {
            try await body(fixture, magnet)
        } catch {
            await cleanup([fixture.infoHash, magnet.infoHash])
            throw error
        }
    }

    func body(_ fixture: DLFixtures.Torrent, _ magnet: (uri: String, infoHash: String, name: String)) async throws {
        let p = provider
        let caps = p.capabilities
        let name = p.kind.displayName
        let hash = fixture.infoHash
        let category = "pilothouse-ci"

        let transfer = try await p.transferInfo()
        #expect(transfer.version?.isEmpty == false, "\(name): transferInfo has no version")

        // Add a file (paused so nothing tries to connect) and a magnet.
        var options = DLAddOptions(paused: true)
        if caps.contains(.categories) { options.category = category }
        if caps.contains(.tags) { options.tags = ["pilothouse", "ci"] }
        try await p.add(file: fixture.data, filename: fixture.name + ".torrent", options: options)
        try await waitFor(hash, "torrent file added") { _ in true }
        try await p.add(url: magnet.uri, options: DLAddOptions(paused: true))
        try await eventually("\(name): magnet added") { try await item(magnet.infoHash) != nil }

        // Mapped fields.
        let added = try #require(try await item(hash))
        let id = added.id   // client-native id (Deluge/qBittorrent use lower-case hashes)
        let magnetID = try #require(try await item(magnet.infoHash)).id
        #expect(added.protocol == .torrent)
        #expect(added.name == fixture.name)
        #expect(added.id.uppercased() == hash)
        #expect(added.size == fixture.totalSize, "\(name): size \(added.size) ≠ \(fixture.totalSize)")
        #expect((0...1).contains(added.progress))
        #expect(added.state == .paused, "\(name): added paused but state is \(added.state) (\(added.rawState))")
        #expect(added.savePath?.isEmpty == false)
        if caps.contains(.categories) {
            try await waitFor(hash, "category set on add") { $0.category == category }
            #expect(try await p.categories().contains(category))
        }
        if caps.contains(.tags) { #expect(Set(added.tags) == ["pilothouse", "ci"]) }

        // Resume / pause.
        try await p.resume([id])
        try await waitFor(hash, "resumed") { $0.state != .paused && $0.state != .completed }
        try await p.pause([id])
        try await waitFor(hash, "paused") { $0.state == .paused }
        if caps.contains(.pauseAll) {
            try await p.resumeAll()
            try await waitFor(hash, "resumed by resumeAll") { $0.state != .paused }
            try await p.pauseAll()
            try await waitFor(hash, "paused by pauseAll") { $0.state == .paused }
        }

        // Category / tags.
        if caps.contains(.categories) {
            try await p.setCategory([id], category: nil)
            try await waitFor(hash, "category cleared") { $0.category == nil }
            try await p.setCategory([id], category: "pilothouse-other")
            try await waitFor(hash, "category changed") { $0.category == "pilothouse-other" }
        }
        if caps.contains(.tags) {
            try await p.setTags([id], add: ["extra"], remove: ["ci"])
            try await waitFor(hash, "tags changed") { Set($0.tags) == ["pilothouse", "extra"] }
        }

        // Priority and queue.
        if caps.contains(.priority) {
            try await p.setPriority([id], priority: 1)
            try await waitFor(hash, "priority high") { $0.priority == 1 }
            try await p.setPriority([id], priority: -1)
            try await waitFor(hash, "priority low") { $0.priority == -1 }
            try await p.setPriority([id], priority: 0)
            try await waitFor(hash, "priority normal") { $0.priority == 0 }
        }
        if caps.contains(.queueOrder) {
            try await p.moveInQueue([id], toTop: false)
            try await eventually("\(name): moved to bottom") {
                let items = try await p.items()
                let positions = items.compactMap(\.queuePosition)
                guard let mine = items.first(where: { $0.infoHash == hash })?.queuePosition else { return false }
                return mine == positions.max()
            }
            try await p.moveInQueue([id], toTop: true)
            try await waitFor(hash, "moved to top") { $0.queuePosition == 1 }
        }

        // Files.
        if caps.contains(.files) {
            let files = try await p.files(id)
            #expect(files.count == 2, "\(name): \(files.count) files")
            #expect(files.map { ($0.path as NSString).lastPathComponent }.sorted() == fixture.files)
            #expect(files.map(\.size).reduce(0, +) == fixture.totalSize)
            if caps.contains(.filePriority), let second = files.first(where: { $0.path.hasSuffix("b.bin") }) {
                try await p.setFilePriority(id, files: [second.id], priority: -1)
                try await eventually("\(name): file skipped") { try await p.files(id).first { $0.id == second.id }?.priority == -1 }
                try await p.setFilePriority(id, files: [second.id], priority: 1)
                try await eventually("\(name): file high") { try await p.files(id).first { $0.id == second.id }?.priority ?? 0 >= 1 }
                try await p.setFilePriority(id, files: [second.id], priority: 0)
                try await eventually("\(name): file normal") { try await p.files(id).first { $0.id == second.id }?.priority == 0 }
            }
        }

        // Limits.
        if caps.contains(.perItemLimits) {
            try await p.setLimits([id], download: 1_024_000, upload: 512_000)
            try await p.setLimits([id], download: nil, upload: nil)
        }
        if caps.contains(.globalLimits) {
            try await p.setGlobalLimits(download: 1_024_000, upload: 512_000)
            try await eventually("\(name): global limits set") {
                let t = try await p.transferInfo()
                return t.downloadLimit == 1_024_000 && t.uploadLimit == 512_000
            }
            try await p.setGlobalLimits(download: nil, upload: nil)
            try await eventually("\(name): global limits cleared") {
                let t = try await p.transferInfo()
                return t.downloadLimit == nil && t.uploadLimit == nil
            }
        }
        if caps.contains(.alternativeSpeeds) {
            try await p.setAlternativeSpeeds(true)
            try await eventually("\(name): alt speeds on") { try await p.transferInfo().alternativeSpeedsEnabled == true }
            try await p.setAlternativeSpeeds(false)
            try await eventually("\(name): alt speeds off") { try await p.transferInfo().alternativeSpeedsEnabled == false }
        }

        // Maintenance.
        if caps.contains(.recheck) { try await p.recheck([id]) }
        if caps.contains(.reannounce) {
            try await p.resume([id])
            try await p.reannounce([id])
            try await p.pause([id])
        }
        if caps.contains(.rename) {
            let newName = fixture.name + "-renamed"
            try await p.rename(id, to: newName)
            try await eventually("\(name): renamed") {
                if try await p.files(id).allSatisfy({ $0.path.hasPrefix(newName + "/") }) { return true }
                return try await item(hash)?.name == newName
            }
        }
        if caps.contains(.move), let movePath {
            try await p.move([id], to: movePath)
            try await waitFor(hash, "moved to \(movePath)") { $0.savePath == movePath }
        }

        // Delete (with data) and check nothing is left.
        try await p.delete([id, magnetID], deleteData: true)
        try await eventually("\(name): deleted") {
            let left = try await p.items().filter { $0.infoHash == hash || $0.infoHash == magnet.infoHash }
            return left.isEmpty
        }
    }

    /// Best-effort removal when an expectation failed midway.
    func cleanup(_ hashes: [String]) async {
        let present = (try? await provider.items().filter { hashes.contains($0.infoHash ?? "") }.map(\.id)) ?? []
        if !present.isEmpty { try? await provider.delete(present, deleteData: true) }
    }
}

/// Exercises a usenet provider: queue actions on jobs that can't download, then history
/// delete / retry on a job whose NZB URL fails.
struct UsenetRoundTrip {
    let provider: any DownloadClientProvider
    let missingURLBase: String

    func item(named name: String) async throws -> DLItem? {
        try await provider.items().first { $0.name == name }
    }

    func waitFor(_ name: String, _ what: String, _ check: @escaping (DLItem) -> Bool) async throws {
        try await eventually("\(provider.kind.displayName): \(what)") {
            guard let i = try await item(named: name) else { return false }
            return check(i)
        }
    }

    func run() async throws {
        let tag = String(UUID().uuidString.prefix(8).lowercased())
        do {
            try await body(tag)
        } catch {
            await cleanup(prefix: "pilothouse-ci-\(tag)", missing: "pilothouse-missing-\(tag)")
            throw error
        }
    }

    func body(_ tag: String) async throws {
        let p = provider
        let caps = p.capabilities
        let label = p.kind.displayName
        let first = "pilothouse-ci-\(tag)-a", second = "pilothouse-ci-\(tag)-b"
        let missing = "pilothouse-missing-\(tag)"

        let transfer = try await p.transferInfo()
        #expect(transfer.version?.isEmpty == false, "\(label): transferInfo has no version")
        let categories = try await p.categories()
        #expect(!categories.isEmpty, "\(label): no categories")

        // Add two jobs paused.
        try await p.add(file: DLFixtures.nzb(name: first), filename: first + ".nzb", options: DLAddOptions(paused: true))
        try await p.add(file: DLFixtures.nzb(name: second), filename: second + ".nzb", options: DLAddOptions(paused: true))
        try await waitFor(first, "first job queued") { _ in true }
        try await waitFor(second, "second job queued") { _ in true }

        let job = try #require(try await item(named: first))
        let secondID = try #require(try await item(named: second)).id
        #expect(job.protocol == .usenet)
        #expect(job.state == .paused, "\(label): added paused but state is \(job.state) (\(job.rawState))")
        #expect(job.size > 700_000 && job.size < 800_000, "\(label): size \(job.size)")
        #expect(job.progress == 0)
        #expect(job.queuePosition != nil)
        let id = job.id

        // Resume / pause.
        try await p.resume([id])
        try await waitFor(first, "resumed") { $0.state != .paused }
        try await p.pause([id])
        try await waitFor(first, "paused") { $0.state == .paused }

        // Priority (-2 is never sent: it means "paused" in SAB).
        for prio in [1, 2, -1, 0] {
            try await p.setPriority([id], priority: prio)
            try await waitFor(first, "priority \(prio)") { $0.priority == prio }
        }

        // Category.
        let cat = categories[0]
        try await p.setCategory([id], category: cat)
        try await waitFor(first, "category \(cat)") { $0.category?.lowercased() == cat.lowercased() }
        try await p.setCategory([id], category: nil)
        try await waitFor(first, "category cleared") { $0.category == nil }

        // Queue order.
        try await p.moveInQueue([secondID], toTop: true)
        try await eventually("\(label): second job on top") {
            try await p.items().first { $0.queuePosition == 1 }?.id == secondID
        }
        try await p.moveInQueue([secondID], toTop: false)
        try await eventually("\(label): second job at bottom") {
            let items = try await p.items()
            return items.first { $0.id == secondID }?.queuePosition == items.compactMap(\.queuePosition).max()
        }

        // Files.
        if caps.contains(.files) {
            let files = try await p.files(id)
            #expect(files.count == 2, "\(label): \(files.count) files")
        }

        // Rename.
        if caps.contains(.rename) {
            let renamed = first + "-renamed"
            try await p.rename(id, to: renamed)
            try await eventually("\(label): renamed") { try await p.items().contains { $0.id == id && $0.name == renamed } }
        }

        // Global limit and whole-queue pause.
        try await p.setGlobalLimits(download: 1_024_000, upload: nil)
        try await eventually("\(label): speed limit set") { try await p.transferInfo().downloadLimit == 1_024_000 }
        try await p.setGlobalLimits(download: nil, upload: nil)
        try await eventually("\(label): speed limit cleared") { try await p.transferInfo().downloadLimit == nil }
        try await p.pauseAll()
        try await eventually("\(label): queue paused") { try await p.transferInfo().paused == true }
        try await p.resumeAll()
        try await eventually("\(label): queue resumed") { try await p.transferInfo().paused == false }

        // Delete both jobs with their files.
        try await p.delete([id, secondID], deleteData: true)
        try await eventually("\(label): jobs deleted") { try await !p.items().contains { $0.id == id || $0.id == secondID } }

        // A failing NZB URL lands in history as failed: retry it, then delete it.
        let url = "\(missingURLBase)/\(missing).nzb"
        try await p.add(url: url, options: DLAddOptions())
        var failed: DLItem?
        try await eventually("\(label): failed URL job in history", timeout: 60) {
            failed = try await p.history(limit: 50).first { $0.name.contains(missing) && $0.state == .error }
            return failed != nil
        }
        let f = try #require(failed)
        #expect(f.errorMessage?.isEmpty == false, "\(label): failed job without error message")
        try await p.retry([f.id])
        try await eventually("\(label): retried job failed again", timeout: 60) {
            let h = try await p.history(limit: 50).filter { $0.name.contains(missing) }
            let q = try await p.items().filter { $0.name.contains(missing) }
            return q.isEmpty && h.contains { $0.state == .error }
        }
        let ids = try await p.history(limit: 50).filter { $0.name.contains(missing) }.map(\.id)
        try await p.deleteHistory(ids, deleteData: true)
        try await eventually("\(label): history deleted") {
            try await !p.history(limit: 50).contains { $0.name.contains(missing) }
        }
    }

    /// Best-effort removal of anything this run added.
    func cleanup(prefix: String, missing: String) async {
        let p = provider
        if let q = try? await p.items().filter({ $0.name.hasPrefix(prefix) || $0.name.contains(missing) }).map(\.id), !q.isEmpty {
            try? await p.delete(q, deleteData: true)
        }
        if let h = try? await p.history(limit: 100).filter({ $0.name.hasPrefix(prefix) || $0.name.contains(missing) }).map(\.id), !h.isEmpty {
            try? await p.deleteHistory(h, deleteData: true)
        }
    }
}
