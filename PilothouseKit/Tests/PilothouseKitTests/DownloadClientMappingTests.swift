import Foundation
import Testing
@testable import PilothouseKit

/// Offline mapping tests (state, priority, sizes, post-processing) from recorded-shape fixtures.
@Suite("Download client mappings")
struct DownloadClientMappingTests {
    static func json(_ s: String) throws -> JSONValue {
        try JSONCoding.decoder.decode(JSONValue.self, from: Data(s.utf8))
    }

    // MARK: Transmission

    @Test func transmissionStates() {
        typealias T = TransmissionDownloadProvider
        #expect(T.state(status: 0, error: 0, percentDone: 0.3) == .paused)
        #expect(T.state(status: 0, error: 0, percentDone: 1) == .completed)
        #expect(T.state(status: 2, error: 0, percentDone: 0.5) == .checking)
        #expect(T.state(status: 3, error: 0, percentDone: 0) == .queued)
        #expect(T.state(status: 4, error: 0, percentDone: 0.1) == .downloading)
        #expect(T.state(status: 4, error: 0, percentDone: 0.1, isStalled: true) == .stalled)
        #expect(T.state(status: 6, error: 0, percentDone: 1) == .seeding)
        #expect(T.state(status: 4, error: 2, percentDone: 0.1) == .downloading)   // tracker error isn't fatal
        #expect(T.state(status: 0, error: 3, percentDone: 0.1) == .error)         // local error
    }

    @Test func transmissionItem() throws {
        let t = try Self.json("""
        {"id": 7, "hashString": "abcdef0123456789abcdef0123456789abcdef01", "name": "Some.Linux.iso", "status": 4,
         "error": 2, "errorString": "Tracker gave HTTP 404", "percentDone": 0.25, "sizeWhenDone": 4000, "totalSize": 5000,
         "downloadedEver": 1000, "uploadedEver": 10, "rateDownload": 2048, "rateUpload": 0, "eta": -1, "uploadRatio": -1,
         "peersSendingToUs": 3, "peersConnected": 5, "labels": ["linux", "iso"], "downloadDir": "/data",
         "addedDate": 1700000000, "doneDate": 0, "queuePosition": 0, "bandwidthPriority": 1,
         "trackers": [{"announce": "http://tracker.example/announce"}]}
        """)
        let i = TransmissionDownloadProvider.item(t)
        #expect(i.id == "abcdef0123456789abcdef0123456789abcdef01")
        #expect(i.infoHash == "ABCDEF0123456789ABCDEF0123456789ABCDEF01")
        #expect(i.state == .downloading && i.rawState == "downloading (error)")
        #expect(i.progress == 0.25 && i.size == 4000 && i.downloaded == 1000)
        #expect(i.eta == nil && i.ratio == nil)
        #expect(i.category == nil && i.tags == ["linux", "iso"])
        #expect(i.queuePosition == 1 && i.priority == 1)
        #expect(i.errorMessage == "Tracker gave HTTP 404")
        #expect(i.addedAt == Date(timeIntervalSince1970: 1_700_000_000) && i.completedAt == nil)
        #expect(i.tracker == "http://tracker.example/announce")
    }

    @Test func transmissionFiles() throws {
        let t = try Self.json("""
        {"files": [{"name": "d/a", "length": 100, "bytesCompleted": 50}, {"name": "d/b", "length": 0, "bytesCompleted": 0},
                   {"name": "d/c", "length": 10, "bytesCompleted": 10}],
         "fileStats": [{"wanted": true, "priority": 0}, {"wanted": false, "priority": 0}, {"wanted": true, "priority": 1}]}
        """)
        let f = TransmissionDownloadProvider.files(t)
        #expect(f.map(\.priority) == [0, -1, 1])
        #expect(f[0].progress == 0.5 && f[2].progress == 1)
    }

    @Test func endpointSplitting() {
        func split(_ url: String) -> (String, String) {
            let (c, p) = DownloadClientSupport.splitEndpoint(ServiceConfig(kind: .transmission, url: url), defaultPath: "/transmission/rpc",
                                                             suffixes: ["/transmission/rpc", "/rpc"])
            return (c.url, p)
        }
        #expect(split("http://h:9091") == ("http://h:9091", "/transmission/rpc"))
        #expect(split("http://h:9091/transmission/rpc/") == ("http://h:9091", "/transmission/rpc"))
        #expect(split("https://h/tr/transmission/rpc") == ("https://h/tr", "/transmission/rpc"))
        let (rt, path) = DownloadClientSupport.splitEndpoint(ServiceConfig(kind: .rtorrent, url: "https://h/rutorrent/RPC2"),
                                                             defaultPath: "/RPC2", suffixes: ["/RPC2"])
        #expect(rt.url == "https://h/rutorrent" && path == "/RPC2")
    }

    // MARK: Deluge

    @Test func delugeItem() throws {
        let t = try Self.json("""
        {"name": "x", "state": "Paused", "progress": 100.0, "total_wanted": 2048, "all_time_download": 2048,
         "total_uploaded": 0, "download_payload_rate": 0, "upload_payload_rate": 0, "eta": 0, "ratio": -1, "num_seeds": 0,
         "num_peers": 0, "label": "movies", "download_location": "/dl", "time_added": 1700000000.5, "completed_time": 1700000100,
         "queue": -1, "tracker_host": "example.org", "message": "OK"}
        """)
        let i = DelugeDownloadProvider.item(hash: "abc", t)
        #expect(i.state == .completed && i.progress == 1)
        #expect(i.category == "movies" && i.savePath == "/dl")
        #expect(i.eta == nil && i.ratio == nil && i.queuePosition == nil && i.errorMessage == nil)
        #expect(i.tracker == "example.org" && i.infoHash == "ABC")
        #expect(DelugeDownloadProvider.state("Paused", progress: 40) == .paused)
        #expect(DelugeDownloadProvider.state("Allocating", progress: 0) == .checking)
        #expect(DelugeDownloadProvider.state("Error", progress: 0) == .error)
        #expect([0, 1, 4, 5, 7].map(DelugeDownloadProvider.filePriority) == [-1, 0, 0, 1, 2])
        #expect([-1, 0, 1, 2].map(DelugeDownloadProvider.delugePriority) == [0, 4, 6, 7])
        #expect(DelugeDownloadProvider.kib(1_024_000) == 1000 && DelugeDownloadProvider.kib(nil) == -1)
    }

    // MARK: rTorrent

    @Test func xmlrpcParsing() throws {
        let xml = """
        <?xml version="1.0"?><methodResponse><params><param><value><array><data>
        <value><array><data><value><string>HASH1</string></value><value><i8>12884901888</i8></value>
        <value><string>caf%C3%A9%20films</string></value></data></array></value>
        <value><struct><member><name>a</name><value><i4>1</i4></value></member>
        <member><name>b</name><value>untyped</value></member></struct></value>
        </data></array></value></param></params></methodResponse>
        """
        let v = try XMLRPC.parseResponse(Data(xml.utf8))
        #expect(v[0]?[0]?.stringValue == "HASH1")
        #expect(v[0]?[1]?.int64Value == 12_884_901_888)
        #expect(RTorrentDownloadProvider.decodeLabel(v[0]?[2]?.stringValue ?? "") == "café films")
        guard case .struct(let m)? = v[1] else { Issue.record("no struct"); return }
        #expect(m["a"]?.intValue == 1 && m["b"]?.stringValue == "untyped")

        let fault = """
        <?xml version="1.0"?><methodResponse><fault><value><struct><member><name>faultCode</name><value><i4>-506</i4></value>
        </member><member><name>faultString</name><value><string>Method 'x' not defined</string></value></member></struct></value></fault></methodResponse>
        """
        #expect(throws: XMLRPCFault.self) { try XMLRPC.parseResponse(Data(fault.utf8)) }
        let req = String(decoding: XMLRPC.request("m", [.struct(["params": [], "methodName": "x"]), "a<b"]), as: UTF8.self)
        #expect(req.contains("<name>methodName</name><value><string>x</string></value></member><member><name>params</name>"))
        #expect(req.contains("a&lt;b"))
    }

    @Test func rtorrentItem() {
        let row: [XMLRPCValue] = [
            "HASH", "name", 1, 1, 0, 0, .int(1000), .int(250), .int(5), .int(100), .int(0), .int(1500), 2, 3,
            "tv%20shows", "/dl/name", .int(1_700_000_000), .int(0), 3, "Tracker: [timeout]", .int(750), 1, 0
        ]
        let i = RTorrentDownloadProvider.item(row)
        #expect(i.state == .downloading && i.rawState == "downloading")
        #expect(i.progress == 0.25 && i.ratio == 1.5 && i.eta == 7.5.rounded(.down))
        #expect(i.category == "tv shows" && i.priority == 1)
        #expect(i.errorMessage == "Tracker: [timeout]")
        #expect(RTorrentDownloadProvider.state(started: false, active: false, complete: true, hashing: false) == .completed)
        #expect(RTorrentDownloadProvider.state(started: true, active: false, complete: false, hashing: false) == .paused)
        #expect(RTorrentDownloadProvider.state(started: true, active: true, complete: true, hashing: false) == .seeding)
        #expect(RTorrentDownloadProvider.state(started: true, active: true, complete: false, hashing: true) == .checking)
        #expect([-2, -1, 0, 1, 2].map(RTorrentDownloadProvider.rtPriority) == [1, 1, 2, 3, 3])
        #expect(RTorrentDownloadProvider.encodeLabel("tv shows/4k") == "tv%20shows%2F4k")
    }

    @Test func rtorrentDeleteGuard() {
        func safe(_ p: String, _ name: String, _ d: String) -> Bool { RTorrentDownloadProvider.isSafeToDelete(p, name: name, defaultDirectory: d) }
        #expect(safe("/downloads/complete/Some.Torrent", "Some.Torrent", "/downloads/complete/"))
        #expect(!safe("/downloads/complete", "complete", "/downloads/complete/"))
        #expect(!safe("/downloads", "downloads", "/downloads/complete"))
        #expect(!safe("/downloads/complete/../etc", "etc", "/downloads/complete"))
        #expect(!safe("/single", "single", ""))
        #expect(!safe("relative/path", "path", ""))
        #expect(!safe("/", "", ""))
        // Multi-file torrent pointed at a shared folder: the folder isn't the torrent's own.
        #expect(!safe("/data/movies", "Some.Movie.2024", "/downloads"))
        // Ancestor of the default directory.
        #expect(!safe("/srv/data", "data", "/srv/data/torrents/complete"))
    }

    // MARK: SABnzbd

    @Test func sabQueueSlot() throws {
        let s = try Self.json("""
        {"index": 2, "nzo_id": "SABnzbd_nzo_1", "priority": "High", "filename": "Show.S01E01", "labels": [],
         "cat": "tv", "mbleft": "512.00", "mb": "1024.00", "percentage": "50", "status": "Downloading",
         "timeleft": "1:02:03:04", "time_added": 1700000000}
        """)
        let i = SABnzbdDownloadProvider.queueItem(s, speed: 4096)
        #expect(i.protocol == .usenet && i.state == .downloading && i.rawState == "Downloading")
        #expect(i.progress == 0.5 && i.size == 1_073_741_824 && i.downloaded == 536_870_912)
        #expect(i.eta == 93_784 && i.downloadSpeed == 4096)
        #expect(i.category == "tv" && i.priority == 1 && i.queuePosition == 3)
        let url = try Self.json(#"{"nzo_id": "x", "filename": "Trying to fetch", "cat": "*", "status": "Grabbing", "priority": "Force"}"#)
        let u = SABnzbdDownloadProvider.queueItem(url)
        #expect(u.state == .queued && u.category == nil && u.priority == 2 && u.eta == nil)
        for (status, state) in [("Paused", DLState.paused), ("Queued", .queued), ("Fetching", .queued), ("Propagating", .queued)] {
            #expect(SABnzbdDownloadProvider.queueState(status) == state)
        }
    }

    @Test func sabHistorySlots() throws {
        let failed = try Self.json("""
        {"nzo_id": "n1", "name": "Bad.Release", "status": "Failed", "fail_message": "Repair failed, not enough repair blocks",
         "bytes": 1000, "category": "movies", "completed": 1700000000, "action_line": "", "storage": ""}
        """)
        let f = SABnzbdDownloadProvider.historyItem(failed)
        #expect(f.state == .error && f.errorMessage == "Repair failed, not enough repair blocks" && f.category == "movies")
        let repairing = try Self.json(#"{"nzo_id": "n2", "name": "R", "status": "Repairing", "action_line": "Repairing: 45%", "bytes": 5}"#)
        let r = SABnzbdDownloadProvider.historyItem(repairing)
        #expect(r.state == .postProcessing && r.postProcessingStage == "Repairing: 45%")
        let running = try Self.json(#"{"nzo_id": "n3", "name": "S", "status": "Running", "action_line": ""}"#)
        #expect(SABnzbdDownloadProvider.historyItem(running).postProcessingStage == "Running script")
        let done = try Self.json(#"{"nzo_id": "n4", "name": "D", "status": "Completed", "bytes": 7, "storage": "/done/D", "completed": 1700000000}"#)
        let d = SABnzbdDownloadProvider.historyItem(done)
        #expect(d.state == .completed && d.progress == 1 && d.savePath == "/done/D" && d.errorMessage == nil && d.completedAt != nil)
    }

    @Test func sabPriorities() {
        let p = SABnzbdDownloadProvider.priority
        #expect(p("Force") == 2 && p("High") == 1 && p("Normal") == 0 && p("Low") == -1 && p("Paused") == -2)
        #expect(p(.number(1)) == 1 && p("-1") == -1 && p(nil) == nil)
        // -2 would pause the job in SAB: the lowest we send is Low.
        #expect([-2, -1, 0, 1, 2, 5].map(SABnzbdDownloadProvider.sabPriority) == [-1, -1, 0, 1, 2, 2])
        #expect(SABnzbdDownloadProvider.parseTimeLeft("0:12:34") == 754)
        #expect(SABnzbdDownloadProvider.parseTimeLeft("0:00:00") == nil)
    }

    // MARK: NZBGet

    @Test func nzbgetGroup() throws {
        let g = try Self.json("""
        {"NZBID": 12, "NZBName": "Movie.2024", "Status": "REPAIRING", "Category": "Movies", "FileSizeLo": 1, "FileSizeHi": 1,
         "RemainingSizeLo": 0, "RemainingSizeHi": 0, "MaxPriority": 50, "PostInfoText": "", "PostStageProgress": 455,
         "DestDir": "/dl/inter/Movie.2024.#12"}
        """)
        let i = NZBGetDownloadProvider.queueItem(g)
        #expect(i.id == "12" && i.size == 4_294_967_297 && i.progress == 1)
        #expect(i.state == .postProcessing && i.postProcessingStage == "Repairing 45%")
        #expect(i.priority == 1 && i.category == "Movies")
        let unpack = try Self.json(#"{"NZBID": 1, "Status": "UNPACKING", "PostInfoText": "Unpacking Movie.rar", "FileSizeLo": 10}"#)
        #expect(NZBGetDownloadProvider.queueItem(unpack).postProcessingStage == "Unpacking Movie.rar")
        let queued = try Self.json(#"{"NZBID": 2, "Status": "QUEUED", "PostInfoText": "NONE", "FileSizeLo": 10, "RemainingSizeLo": 10}"#)
        let q = NZBGetDownloadProvider.queueItem(queued)
        #expect(q.state == .queued && q.postProcessingStage == nil && q.progress == 0)
        for s in ["PP_QUEUED", "LOADING_PARS", "VERIFYING_SOURCES", "UNPACKING", "EXECUTING_SCRIPT"] {
            #expect(NZBGetDownloadProvider.queueState(s) == .postProcessing)
        }
        #expect(NZBGetDownloadProvider.stageName("EXECUTING_SCRIPT") == "Running script")
    }

    @Test func nzbgetHistory() throws {
        let h = try Self.json(#"{"NZBID": 3, "Name": "X", "Status": "FAILURE/PAR", "Category": "", "FileSizeLo": 100, "HistoryTime": 1700000000}"#)
        let i = NZBGetDownloadProvider.historyItem(h)
        #expect(i.state == .error && i.errorMessage == "Repair failed" && i.category == nil)
        let ok = try Self.json(#"{"NZBID": 4, "Name": "Y", "Status": "SUCCESS/ALL", "FileSizeLo": 100}"#)
        #expect(NZBGetDownloadProvider.historyItem(ok).state == .completed && NZBGetDownloadProvider.historyItem(ok).errorMessage == nil)
        let warn = try Self.json(#"{"NZBID": 5, "Name": "Z", "Status": "WARNING/SCRIPT"}"#)
        #expect(NZBGetDownloadProvider.historyItem(warn).state == .completed)
        #expect(NZBGetDownloadProvider.historyItem(warn).errorMessage == "Post-processing script failed")
        #expect(NZBGetDownloadProvider.historyState("DELETED/MANUAL") == .error)
    }

    @Test func nzbgetPriorities() {
        #expect([-100, -50, 0, 50, 100, 900].map(NZBGetDownloadProvider.priority) == [-2, -1, 0, 1, 2, 2])
        #expect([-2, -1, 0, 1, 2].map(NZBGetDownloadProvider.nzbgetPriority) == [-100, -50, 0, 50, 900])
        #expect(DownloadClientSupport.int64(lo: .number(-1), hi: .number(0)) == 4_294_967_295)   // Lo sent as signed int
    }

    // MARK: Fixtures

    @Test func sha1AndTorrentFixture() {
        #expect(SHA1.hex(SHA1.hash(Data("abc".utf8))) == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(SHA1.hex(SHA1.hash(Data())) == "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        let t = DLFixtures.torrent(name: "fixture")
        #expect(t.infoHash.count == 40 && t.totalSize == 65_536)
        #expect(String(decoding: t.data.prefix(11), as: UTF8.self) == "d8:announce")
    }

    @Test func factoryAndRegistry() {
        for kind in DownloadClientFactory.kinds {
            #expect(DownloadClientFactory.make(ServiceConfig(kind: kind))?.kind == kind)
            #expect(ProviderRegistry.isImplemented(kind))
        }
        #expect(DownloadClientFactory.make(ServiceConfig(kind: .radarr)) == nil)
        #expect(ServiceKind.deluge.usesLogin && !ServiceKind.deluge.usesUsername)
        #expect(ServiceKind.transmission.usesUsername && ServiceKind.nzbget.usesUsername)
        #expect(ServiceKind.sabnzbd.usesAPIKey)
    }
}
