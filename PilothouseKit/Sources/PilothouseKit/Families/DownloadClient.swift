import Foundation

/// The download-client family: torrent (qBittorrent, Transmission, Deluge, rTorrent) and
/// usenet (SABnzbd, NZBGet) clients behind one contract, so the unified Downloads list,
/// the dashboard, widgets and the media graph work with any of them.

public enum DLProtocol: String, Sendable, Hashable, Codable { case torrent, usenet }

/// Normalized phase of a download.
public enum DLState: String, Sendable, Hashable, Codable, CaseIterable {
    case queued, checking, downloading, stalled, paused, seeding, completed
    case postProcessing   // usenet: verify / repair / unpack / scripts
    case moving, error, unknown

    public var isActive: Bool { self == .downloading || self == .seeding || self == .checking || self == .postProcessing || self == .moving }
    public var isFinished: Bool { self == .seeding || self == .completed }
}

/// One download, client-agnostic.
public struct DLItem: Sendable, Hashable, Identifiable {
    /// Client-specific identifier (torrent hash, Transmission id, SAB nzo_id, NZBGet NZBID…).
    public var id: String
    public var name: String
    public var `protocol`: DLProtocol
    public var state: DLState
    /// Raw client state, shown as detail ("stalledDL", "Repairing", "PP_UNPACKING"…).
    public var rawState: String
    public var progress: Double              // 0…1
    public var size: Int64
    public var downloaded: Int64
    public var uploaded: Int64
    public var downloadSpeed: Int            // bytes/s
    public var uploadSpeed: Int
    public var eta: TimeInterval?            // nil when unknown / infinite
    public var ratio: Double?
    public var seeds: Int?
    public var peers: Int?
    /// Category (qBittorrent/SAB/NZBGet) or label (Transmission/Deluge/rTorrent).
    public var category: String?
    public var tags: [String]
    public var savePath: String?
    public var addedAt: Date?
    public var completedAt: Date?
    public var queuePosition: Int?
    /// Usenet priority or torrent bandwidth priority, normalized to -2…2 (very low…force).
    public var priority: Int?
    public var errorMessage: String?
    /// Usenet post-processing stage ("Verifying", "Repairing 45%", "Unpacking"…).
    public var postProcessingStage: String?
    public var tracker: String?
    /// Torrent info-hash, used by the media graph to link *arr history (downloadId) to this item.
    public var infoHash: String?

    public init(id: String, name: String, protocol: DLProtocol, state: DLState, rawState: String = "", progress: Double = 0,
                size: Int64 = 0, downloaded: Int64 = 0, uploaded: Int64 = 0, downloadSpeed: Int = 0, uploadSpeed: Int = 0,
                eta: TimeInterval? = nil, ratio: Double? = nil, seeds: Int? = nil, peers: Int? = nil, category: String? = nil,
                tags: [String] = [], savePath: String? = nil, addedAt: Date? = nil, completedAt: Date? = nil,
                queuePosition: Int? = nil, priority: Int? = nil, errorMessage: String? = nil,
                postProcessingStage: String? = nil, tracker: String? = nil, infoHash: String? = nil) {
        self.id = id; self.name = name; self.protocol = `protocol`; self.state = state; self.rawState = rawState
        self.progress = progress; self.size = size; self.downloaded = downloaded; self.uploaded = uploaded
        self.downloadSpeed = downloadSpeed; self.uploadSpeed = uploadSpeed; self.eta = eta; self.ratio = ratio
        self.seeds = seeds; self.peers = peers; self.category = category; self.tags = tags; self.savePath = savePath
        self.addedAt = addedAt; self.completedAt = completedAt; self.queuePosition = queuePosition; self.priority = priority
        self.errorMessage = errorMessage; self.postProcessingStage = postProcessingStage; self.tracker = tracker
        self.infoHash = infoHash
    }
}

/// Client-wide transfer status.
public struct DLTransferInfo: Sendable, Hashable {
    public var downloadSpeed: Int
    public var uploadSpeed: Int
    public var downloadLimit: Int?           // bytes/s, nil = unlimited
    public var uploadLimit: Int?
    public var alternativeSpeedsEnabled: Bool?
    public var freeSpace: Int64?
    public var paused: Bool?                 // whole queue paused (usenet)
    public var version: String?

    public init(downloadSpeed: Int = 0, uploadSpeed: Int = 0, downloadLimit: Int? = nil, uploadLimit: Int? = nil,
                alternativeSpeedsEnabled: Bool? = nil, freeSpace: Int64? = nil, paused: Bool? = nil, version: String? = nil) {
        self.downloadSpeed = downloadSpeed; self.uploadSpeed = uploadSpeed; self.downloadLimit = downloadLimit
        self.uploadLimit = uploadLimit; self.alternativeSpeedsEnabled = alternativeSpeedsEnabled
        self.freeSpace = freeSpace; self.paused = paused; self.version = version
    }
}

/// A file inside a download.
public struct DLFile: Sendable, Hashable, Identifiable {
    public var id: Int                       // index in the download
    public var path: String
    public var size: Int64
    public var progress: Double
    /// -1 skip, 0 normal, 1 high, 2 maximum.
    public var priority: Int
    public init(id: Int, path: String, size: Int64, progress: Double, priority: Int) {
        self.id = id; self.path = path; self.size = size; self.progress = progress; self.priority = priority
    }
}

/// What a client can do; the UI hides unsupported actions.
public struct DLCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let pauseResume       = DLCapabilities(rawValue: 1 << 0)
    public static let pauseAll          = DLCapabilities(rawValue: 1 << 1)
    public static let deleteWithData    = DLCapabilities(rawValue: 1 << 2)
    public static let recheck           = DLCapabilities(rawValue: 1 << 3)
    public static let reannounce        = DLCapabilities(rawValue: 1 << 4)
    public static let categories        = DLCapabilities(rawValue: 1 << 5)
    public static let tags              = DLCapabilities(rawValue: 1 << 6)
    public static let queueOrder        = DLCapabilities(rawValue: 1 << 7)
    public static let priority          = DLCapabilities(rawValue: 1 << 8)
    public static let perItemLimits     = DLCapabilities(rawValue: 1 << 9)
    public static let globalLimits      = DLCapabilities(rawValue: 1 << 10)
    public static let alternativeSpeeds = DLCapabilities(rawValue: 1 << 11)
    public static let files             = DLCapabilities(rawValue: 1 << 12)
    public static let filePriority      = DLCapabilities(rawValue: 1 << 13)
    public static let move              = DLCapabilities(rawValue: 1 << 14)
    public static let rename            = DLCapabilities(rawValue: 1 << 15)
    public static let addURL            = DLCapabilities(rawValue: 1 << 16)
    public static let addFile           = DLCapabilities(rawValue: 1 << 17)
    public static let history           = DLCapabilities(rawValue: 1 << 18)   // usenet history
    public static let retry             = DLCapabilities(rawValue: 1 << 19)   // usenet retry failed
    public static let trackers          = DLCapabilities(rawValue: 1 << 20)
    public static let rss               = DLCapabilities(rawValue: 1 << 21)
}

/// Options when adding a download.
public struct DLAddOptions: Sendable, Hashable {
    public var category: String?
    public var tags: [String]
    public var savePath: String?
    public var paused: Bool
    public var priority: Int?
    public init(category: String? = nil, tags: [String] = [], savePath: String? = nil, paused: Bool = false, priority: Int? = nil) {
        self.category = category; self.tags = tags; self.savePath = savePath; self.paused = paused; self.priority = priority
    }
}

/// Every download client provider implements this.
public protocol DownloadClientProvider: Sendable {
    var kind: ServiceKind { get }
    var capabilities: DLCapabilities { get }

    func items() async throws -> [DLItem]
    func transferInfo() async throws -> DLTransferInfo
    func categories() async throws -> [String]

    func pause(_ ids: [String]) async throws
    func resume(_ ids: [String]) async throws
    func delete(_ ids: [String], deleteData: Bool) async throws
    func pauseAll() async throws
    func resumeAll() async throws

    func add(url: String, options: DLAddOptions) async throws
    func add(file: Data, filename: String, options: DLAddOptions) async throws

    func setCategory(_ ids: [String], category: String?) async throws
    func setTags(_ ids: [String], add: [String], remove: [String]) async throws
    func setPriority(_ ids: [String], priority: Int) async throws
    func moveInQueue(_ ids: [String], toTop: Bool) async throws
    func setLimits(_ ids: [String], download: Int?, upload: Int?) async throws
    func setGlobalLimits(download: Int?, upload: Int?) async throws
    func setAlternativeSpeeds(_ on: Bool) async throws
    func recheck(_ ids: [String]) async throws
    func reannounce(_ ids: [String]) async throws
    func move(_ ids: [String], to path: String) async throws
    func rename(_ id: String, to name: String) async throws

    func files(_ id: String) async throws -> [DLFile]
    func setFilePriority(_ id: String, files: [Int], priority: Int) async throws

    /// Usenet: finished / failed jobs.
    func history(limit: Int) async throws -> [DLItem]
    func retry(_ ids: [String]) async throws
    func deleteHistory(_ ids: [String], deleteData: Bool) async throws
}

public enum DLError: Error, LocalizedError, Sendable {
    case unsupported(String)
    public var errorDescription: String? {
        switch self { case .unsupported(let what): "\(what) isn't supported by this download client." }
    }
}

/// Defaults: unsupported actions throw, so providers only implement what they can do.
public extension DownloadClientProvider {
    func categories() async throws -> [String] { [] }
    func pauseAll() async throws { throw DLError.unsupported("Pause all") }
    func resumeAll() async throws { throw DLError.unsupported("Resume all") }
    func add(file: Data, filename: String, options: DLAddOptions) async throws { throw DLError.unsupported("Adding files") }
    func setCategory(_ ids: [String], category: String?) async throws { throw DLError.unsupported("Categories") }
    func setTags(_ ids: [String], add: [String], remove: [String]) async throws { throw DLError.unsupported("Tags") }
    func setPriority(_ ids: [String], priority: Int) async throws { throw DLError.unsupported("Priority") }
    func moveInQueue(_ ids: [String], toTop: Bool) async throws { throw DLError.unsupported("Queue order") }
    func setLimits(_ ids: [String], download: Int?, upload: Int?) async throws { throw DLError.unsupported("Per-item limits") }
    func setGlobalLimits(download: Int?, upload: Int?) async throws { throw DLError.unsupported("Speed limits") }
    func setAlternativeSpeeds(_ on: Bool) async throws { throw DLError.unsupported("Alternative speeds") }
    func recheck(_ ids: [String]) async throws { throw DLError.unsupported("Recheck") }
    func reannounce(_ ids: [String]) async throws { throw DLError.unsupported("Reannounce") }
    func move(_ ids: [String], to path: String) async throws { throw DLError.unsupported("Moving") }
    func rename(_ id: String, to name: String) async throws { throw DLError.unsupported("Renaming") }
    func files(_ id: String) async throws -> [DLFile] { [] }
    func setFilePriority(_ id: String, files: [Int], priority: Int) async throws { throw DLError.unsupported("File priority") }
    func history(limit: Int) async throws -> [DLItem] { [] }
    func retry(_ ids: [String]) async throws { throw DLError.unsupported("Retry") }
    func deleteHistory(_ ids: [String], deleteData: Bool) async throws { throw DLError.unsupported("History") }
}
