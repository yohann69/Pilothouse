import Foundation
import Testing
@testable import PilothouseKit

@Suite("Download client family")
struct DownloadClientFamilyTests {
    @Test func qbStateMapping() {
        #expect(QBittorrentDownloadProvider.state("stalledDL") == .stalled)
        #expect(QBittorrentDownloadProvider.state("forcedUP") == .seeding)
        #expect(QBittorrentDownloadProvider.state("stoppedUP") == .completed)
        #expect(QBittorrentDownloadProvider.state("checkingResumeData") == .checking)
        #expect(QBittorrentDownloadProvider.state("missingFiles") == .error)
        #expect(DLState.seeding.isFinished && !DLState.paused.isActive)
    }

    @Test(.enabled(if: Live.available)) func qbLiveReadOnly() async throws {
        let p = QBittorrentDownloadProvider(config: Live.configs[.qbittorrent]!)
        let items = try await p.items()
        let info = try await p.transferInfo()
        #expect(info.version?.isEmpty == false)
        #expect(items.allSatisfy { $0.protocol == .torrent && (0...1).contains($0.progress) && $0.infoHash?.count == 40 })
        if let first = items.first { #expect(try await !p.files(first.id).isEmpty) }
        print("qb items:", items.count, "states:", Set(items.map(\.state.rawValue)).sorted())
    }
}
