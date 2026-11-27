import Foundation

/// Pure mapping from Plex JSON (`Accept: application/json`) to the MediaServer family models.
///
/// Plex is inconsistent about number vs. string encoding (e.g. `/status/sessions` sends ids as strings),
/// so everything goes through `JSONValue`, whose accessors accept both.
public enum PlexMapping {

    // MARK: Containers

    /// The `MediaContainer` object of a response.
    static func container(_ json: JSONValue) -> JSONValue { json["MediaContainer"] ?? json }

    static func metadata(_ json: JSONValue) -> [JSONValue] { container(json)["Metadata"]?.arrayValue ?? [] }

    // MARK: Libraries

    static func libraryType(_ plexType: String?) -> MSLibraryType {
        switch plexType {
        case "movie": .movies
        case "show": .shows
        case "artist": .music
        case "photo": .photos
        default: .other
        }
    }

    /// Plex numeric metadata type used by `type=` filters.
    static func plexTypeNumber(for library: MSLibraryType) -> Int? {
        switch library {
        case .movies: 1
        case .shows: 2
        case .music: 8
        case .photos: 13
        default: nil
        }
    }

    public static func libraries(_ json: JSONValue) -> [MSLibrary] {
        (container(json)["Directory"]?.arrayValue ?? []).compactMap { d in
            guard let id = d["key"]?.stringValue else { return nil }
            return MSLibrary(id: id, title: d["title"]?.stringValue ?? "", type: libraryType(d["type"]?.stringValue),
                             itemCount: nil, art: d["art"]?.stringValue ?? d["composite"]?.stringValue,
                             updatedAt: date(d["scannedAt"] ?? d["updatedAt"]))
        }
    }

    // MARK: Items

    static func kind(_ type: String?) -> MSItem.Kind {
        switch type {
        case "movie": .movie
        case "show": .show
        case "season": .season
        case "episode": .episode
        case "artist": .artist
        case "album": .album
        case "track": .track
        case "collection": .collection
        case "playlist": .playlist
        case "clip": .video
        default: .other
        }
    }

    public static func items(_ json: JSONValue) -> [MSItem] { metadata(json).compactMap(item) }

    public static func item(_ m: JSONValue) -> MSItem? {
        guard let id = m["ratingKey"]?.stringValue else { return nil }
        let type = m["type"]?.stringValue
        var guids = (m["Guid"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }
        if let g = m["guid"]?.stringValue { guids.append(g) }
        let images = m["Image"]?.arrayValue ?? []
        func image(_ t: String) -> String? { images.first { $0["type"]?.stringValue == t }?["url"]?.stringValue }
        let ratings = m["Rating"]?.arrayValue ?? []
        func rating(_ t: String) -> Double? { ratings.first { $0["type"]?.stringValue == t }?["value"]?.doubleValue }

        let cast = (m["Role"]?.arrayValue ?? []).compactMap { r -> MSPerson? in
            guard let name = r["tag"]?.stringValue else { return nil }
            return MSPerson(id: r["id"]?.stringValue ?? r["tagKey"]?.stringValue ?? name, name: name,
                            role: r["role"]?.stringValue, thumb: r["thumb"]?.stringValue)
        }
        let markers = (m["Marker"]?.arrayValue ?? []).compactMap { mk -> MSMarker? in
            let t: MSMarkerType
            switch mk["type"]?.stringValue {
            case "intro": t = .intro
            case "credits": t = .credits
            case "commercial": t = .commercial
            default: return nil
            }
            guard let s = ms(mk["startTimeOffset"]), let e = ms(mk["endTimeOffset"]) else { return nil }
            return MSMarker(type: t, start: s, end: e, title: mk["title"]?.stringValue)
        }
        let chapters = (m["Chapter"]?.arrayValue ?? []).compactMap { c -> MSMarker? in
            guard let s = ms(c["startTimeOffset"]), let e = ms(c["endTimeOffset"]) else { return nil }
            return MSMarker(type: .chapter, start: s, end: e, title: c["tag"]?.stringValue)
        }
        let isPlaylist = type == "playlist"
        return MSItem(
            id: id, kind: kind(type), title: m["title"]?.stringValue ?? "",
            sortTitle: m["titleSort"]?.stringValue, originalTitle: m["originalTitle"]?.stringValue,
            year: m["year"]?.intValue, summary: nonEmpty(m["summary"]?.stringValue), tagline: nonEmpty(m["tagline"]?.stringValue),
            contentRating: m["contentRating"]?.stringValue,
            audienceRating: m["audienceRating"]?.doubleValue ?? rating("audience"),
            criticRating: m["rating"]?.doubleValue ?? rating("critic"),
            userRating: m["userRating"]?.doubleValue,
            duration: ms(m["duration"]), addedAt: date(m["addedAt"]),
            releaseDate: m["originallyAvailableAt"]?.stringValue.flatMap(JSONCoding.parseDate),
            genres: tags(m["Genre"]), studio: m["studio"]?.stringValue, directors: tags(m["Director"]), cast: cast,
            ids: ExternalIDs.parse(guids: guids),
            thumb: m["thumb"]?.stringValue ?? m["parentThumb"]?.stringValue ?? (isPlaylist ? m["composite"]?.stringValue : nil) ?? image("coverPoster"),
            art: m["art"]?.stringValue ?? image("background"),
            logo: image("clearLogo"),
            resumePosition: ms(m["viewOffset"]),
            viewCount: m["viewCount"]?.intValue ?? 0, lastViewedAt: date(m["lastViewedAt"]),
            childCount: m["childCount"]?.intValue, leafCount: m["leafCount"]?.intValue, viewedLeafCount: m["viewedLeafCount"]?.intValue,
            index: m["index"]?.intValue, parentIndex: m["parentIndex"]?.intValue,
            parentID: m["parentRatingKey"]?.stringValue, parentTitle: m["parentTitle"]?.stringValue,
            grandparentID: m["grandparentRatingKey"]?.stringValue, grandparentTitle: m["grandparentTitle"]?.stringValue,
            grandparentThumb: m["grandparentThumb"]?.stringValue, grandparentArt: m["grandparentArt"]?.stringValue,
            libraryID: m["librarySectionID"]?.stringValue,
            media: (m["Media"]?.arrayValue ?? []).compactMap(media),
            markers: markers, chapters: chapters)
    }

    static func media(_ j: JSONValue) -> MSMedia? {
        guard let id = j["id"]?.stringValue else { return nil }
        let name = j["editionTitle"]?.stringValue ?? j["title"]?.stringValue
        return MSMedia(id: id, name: name, bitrate: j["bitrate"]?.intValue, width: j["width"]?.intValue, height: j["height"]?.intValue,
                       container: j["container"]?.stringValue, videoCodec: j["videoCodec"]?.stringValue,
                       audioCodec: j["audioCodec"]?.stringValue.map(normalizeCodec),
                       audioChannels: j["audioChannels"]?.intValue, duration: ms(j["duration"]),
                       parts: (j["Part"]?.arrayValue ?? []).compactMap(part))
    }

    static func part(_ j: JSONValue) -> MSPart? {
        guard let id = j["id"]?.stringValue else { return nil }
        return MSPart(id: id, file: j["file"]?.stringValue, size: j["size"]?.int64Value, container: j["container"]?.stringValue,
                      duration: ms(j["duration"]), streams: (j["Stream"]?.arrayValue ?? []).compactMap(stream))
    }

    /// Plex codec names → the family's lowercase names.
    static func normalizeCodec(_ c: String) -> String {
        switch c.lowercased() {
        case "dca", "dts": "dts"
        case "subrip": "srt"
        case "hdmv_pgs_subtitle", "pgssub": "pgs"
        case "dvd_subtitle": "vobsub"
        case "h265": "hevc"
        case "webvtt", "vtt": "webvtt"
        default: c.lowercased()
        }
    }

    static func stream(_ s: JSONValue) -> MSStream? {
        guard let id = s["id"]?.stringValue else { return nil }
        let type: MSStreamType
        switch s["streamType"]?.intValue {
        case 1: type = .video
        case 2: type = .audio
        case 3: type = .subtitle
        default: return nil   // 4 = lyrics
        }
        let codec = normalizeCodec(s["codec"]?.stringValue ?? "")
        var profile = s["profile"]?.stringValue
        if codec == "dts", let p = profile?.lowercased() {
            profile = p == "ma" ? "dts-hd ma" : p == "hra" ? "dts-hd hra" : p == "x" ? "dts:x" : p
        }
        let title = s["title"]?.stringValue
        let display = s["displayTitle"]?.stringValue ?? s["extendedDisplayTitle"]?.stringValue ?? s["language"]?.stringValue ?? codec.uppercased()
        let extended = s["extendedDisplayTitle"]?.stringValue ?? ""

        var range: MSDynamicRange?
        var doviProfile: Int?
        if type == .video {
            let trc = s["colorTrc"]?.stringValue?.lowercased()
            if s["DOVIPresent"]?.boolValue == true {
                range = .dolbyVision
                doviProfile = s["DOVIProfile"]?.intValue
            } else if display.contains("HDR10+") || extended.contains("HDR10+") {
                range = .hdr10Plus
            } else if trc == "smpte2084" {
                range = .hdr10
            } else if trc == "arib-std-b67" {
                range = .hlg
            } else {
                range = .sdr
            }
        }
        let atmosHaystack = [title, display, extended, profile, s["audioChannelLayout"]?.stringValue].compactMap { $0?.lowercased() }
        let isAtmos = type == .audio && atmosHaystack.contains { $0.contains("atmos") || $0.contains("joc") }
        let key = s["key"]?.stringValue
        return MSStream(
            id: id, type: type, index: s["index"]?.intValue, codec: codec, profile: profile,
            language: s["language"]?.stringValue, languageCode: s["languageCode"]?.stringValue, title: title,
            displayTitle: display, channels: s["channels"]?.intValue, bitrate: s["bitrate"]?.intValue,
            isDefault: s["default"]?.boolValue ?? false, isForced: s["forced"]?.boolValue ?? false,
            isHearingImpaired: s["hearingImpaired"]?.boolValue ?? false, isSelected: s["selected"]?.boolValue ?? false,
            isExternal: type == .subtitle && key != nil, externalURLPath: type == .subtitle ? key : nil,
            width: s["width"]?.intValue, height: s["height"]?.intValue, bitDepth: s["bitDepth"]?.intValue,
            frameRate: s["frameRate"]?.doubleValue, dynamicRange: range, doviProfile: doviProfile, isAtmos: isAtmos)
    }

    /// Part id → Plex part key (`/library/parts/2/1795699197/file.mkv`), used to build direct-play URLs.
    static func partKeys(_ json: JSONValue) -> [String: String] {
        var out: [String: String] = [:]
        for m in metadata(json) {
            for media in m["Media"]?.arrayValue ?? [] {
                for p in media["Part"]?.arrayValue ?? [] {
                    if let id = p["id"]?.stringValue, let key = p["key"]?.stringValue { out[id] = key }
                }
            }
        }
        return out
    }

    // MARK: Hubs

    static func hubStyle(_ identifier: String?) -> MSHub.Style {
        // home.continue, movie.inprogress.1 · home.ondeck · home.movies.recent, movie.recentlyadded.1, music.recent.added.3
        let id = (identifier ?? "").lowercased()
        if id.contains("continue") || id.contains("inprogress") { return .continueWatching }
        if id.contains("ondeck") { return .upNext }
        if id.contains("recentlyadded") || id.contains("recent.added") || (id.hasPrefix("home.") && id.hasSuffix(".recent")) {
            return .recentlyAdded
        }
        return .other
    }

    public static func hubs(_ json: JSONValue) -> [MSHub] {
        (container(json)["Hub"]?.arrayValue ?? []).compactMap { h in
            let identifier = h["hubIdentifier"]?.stringValue ?? h["key"]?.stringValue ?? UUID().uuidString
            return MSHub(id: identifier, title: h["title"]?.stringValue ?? "", style: hubStyle(identifier),
                         libraryID: h["librarySectionID"]?.stringValue,
                         items: (h["Metadata"]?.arrayValue ?? []).compactMap(item))
        }
    }

    // MARK: Sessions

    public static func sessions(_ json: JSONValue) -> [MSSession] {
        metadata(json).compactMap { m in
            guard let item = item(m) else { return nil }
            let player = m["Player"]
            let ts = m["TranscodeSession"]
            let decision: String
            var videoDecision: String?, audioDecision: String?, containerDecision: String?
            var reasons: [String] = []
            if let ts {
                let v = ts["videoDecision"]?.stringValue, a = ts["audioDecision"]?.stringValue
                decision = (v == "transcode" || a == "transcode") ? "transcode" : "copy"
                videoDecision = v; audioDecision = a
                let source = m["Media"]?.arrayValue?.first
                func change(_ label: String, _ from: String?, _ to: String?) -> String {
                    let f = from?.uppercased(), t = to?.uppercased()
                    if let f, let t, f != t { return "\(label): \(f) → \(t)" }
                    return t.map { "\(label): → \($0)" } ?? label
                }
                if v == "transcode" { reasons.append(change("Video", ts["sourceVideoCodec"]?.stringValue, ts["videoCodec"]?.stringValue)) }
                if a == "transcode" { reasons.append(change("Audio", ts["sourceAudioCodec"]?.stringValue, ts["audioCodec"]?.stringValue)) }
                // Any transcode session rewraps the stream; say so when only the container changes.
                containerDecision = "transcode"
                if v != "transcode" && a != "transcode" {
                    let to = ts["container"]?.stringValue
                    let from = ts["sourceContainer"]?.stringValue ?? (source?["container"]?.stringValue == to ? nil : source?["container"]?.stringValue)
                    reasons.append(change("Container", from, to))
                }
            } else {
                decision = "directplay"
                videoDecision = "directplay"; audioDecision = "directplay"; containerDecision = "directplay"
            }
            let id = m["Session"]?["id"]?.stringValue ?? m["sessionKey"]?.stringValue ?? item.id
            let device = [player?["product"]?.stringValue, player?["platform"]?.stringValue]
                .compactMap { nonEmpty($0) }.joined(separator: " · ")
            return MSSession(id: id, user: m["User"]?["title"]?.stringValue ?? "",
                             userThumb: nonEmpty(m["User"]?["thumb"]?.stringValue),
                             player: player?["title"]?.stringValue ?? player?["product"]?.stringValue ?? "",
                             device: device.isEmpty ? nil : device,
                             item: item, state: player?["state"]?.stringValue ?? "playing",
                             position: ms(m["viewOffset"]) ?? 0, decision: decision,
                             bandwidthKbps: m["Session"]?["bandwidth"]?.intValue,
                             videoDecision: videoDecision, audioDecision: audioDecision, containerDecision: containerDecision,
                             transcodeReasons: reasons,
                             isLocal: player?["local"]?.boolValue ?? m["Session"]?["location"]?.stringValue.map { $0 == "lan" })
        }
    }

    // MARK: History

    /// `/status/sessions/history/all` entries. Items deleted since keep their title (with a synthetic id).
    public static func history(_ json: JSONValue) -> [MSHistoryEntry] {
        metadata(json).compactMap { m in
            guard let viewedAt = date(m["viewedAt"]), var o = m.objectValue else { return nil }
            let historyKey = m["historyKey"]?.stringValue.map { $0.split(separator: "/").last.map(String.init) ?? $0 }
            if o["ratingKey"] == nil {
                guard let historyKey else { return nil }
                o["ratingKey"] = .string("history-\(historyKey)")
            }
            guard let item = item(.object(o)) else { return nil }
            return MSHistoryEntry(id: historyKey ?? "\(item.id)@\(Int(viewedAt.timeIntervalSince1970))", item: item, viewedAt: viewedAt,
                                  device: m["deviceID"]?.stringValue)
        }
    }

    // MARK: Notifications (WebSocket)

    /// Maps one `NotificationContainer` message to family events.
    public static func events(_ json: JSONValue) -> [MSEvent] {
        let n = json["NotificationContainer"] ?? json
        switch n["type"]?.stringValue {
        case "timeline":
            return (n["TimelineEntry"]?.arrayValue ?? []).compactMap { e in
                guard e["identifier"]?.stringValue ?? "com.plexapp.plugins.library" == "com.plexapp.plugins.library",
                      let id = e["itemID"]?.stringValue else { return nil }
                // Plex metadata types: 1 movie, 2 show, 3 season, 4 episode, 8 artist, 9 album, 10 track, 18 collection
                if let t = e["type"]?.intValue, ![1, 2, 3, 4, 8, 9, 10, 18].contains(t) { return nil }
                switch e["state"]?.intValue {
                case 0: return .itemAdded(id: id)
                case 5: return .itemUpdated(id: id)
                case 9: return .itemRemoved(id: id)
                default: return nil
                }
            }
        case "activity":
            return (n["ActivityNotification"]?.arrayValue ?? []).compactMap { a in
                guard a["event"]?.stringValue == "ended", let act = a["Activity"],
                      let type = act["type"]?.stringValue, type.hasPrefix("library.") else { return nil }
                return .libraryUpdated(libraryID: act["Context"]?["librarySectionID"]?.stringValue)
            }
        case "playing":
            var out: [MSEvent] = []
            for p in n["PlaySessionStateNotification"]?.arrayValue ?? [] {
                if let id = p["ratingKey"]?.stringValue { out.append(.playbackProgress(itemID: id, position: ms(p["viewOffset"]) ?? 0)) }
                if p["state"]?.stringValue != "playing" { out.append(.sessionsChanged) }
            }
            return out
        case "transcodeSession.start", "transcodeSession.end":
            return [.sessionsChanged]
        default:
            return []
        }
    }

    // MARK: Helpers

    static func ms(_ v: JSONValue?) -> TimeInterval? { v?.doubleValue.map { $0 / 1000 } }
    static func date(_ v: JSONValue?) -> Date? {
        guard let t = v?.doubleValue, t > 0 else { return nil }
        return Date(timeIntervalSince1970: t)
    }
    static func tags(_ v: JSONValue?) -> [String] { (v?.arrayValue ?? []).compactMap { $0["tag"]?.stringValue } }
    static func nonEmpty(_ s: String?) -> String? { s?.isEmpty == true ? nil : s }
}
