import Foundation

/// Maps Jellyfin / Emby DTOs to the media-server family models.
///
/// Image paths stored in `MSItem` are self-describing and resolved by `JellyfinProvider.imageURL`:
/// `"{itemId}/{ImageType}[/{index}]?tag={tag}"` for item images and `"Users/{userId}/Images/Primary?tag=…"`
/// for user avatars.
enum JellyfinMapper {
    static let ticksPerSecond = 10_000_000.0

    static func seconds(_ ticks: Int64?) -> TimeInterval? {
        guard let ticks else { return nil }
        return Double(ticks) / ticksPerSecond
    }

    static func ticks(_ seconds: TimeInterval) -> Int64 { Int64((seconds * ticksPerSecond).rounded()) }

    /// Jellyfin uses 0001-01-01 as "no date".
    static func realDate(_ d: Date?) -> Date? {
        guard let d, d.timeIntervalSince1970 > -2_208_988_800 else { return nil } // after 1900
        return d
    }

    static func imagePath(_ id: String?, _ type: String, tag: String?, index: Int? = nil) -> String? {
        guard let id, !id.isEmpty, let tag, !tag.isEmpty else { return nil }
        return "\(id)/\(type)\(index.map { "/\($0)" } ?? "")?tag=\(tag)"
    }

    // MARK: Libraries

    static func libraryType(_ collectionType: String?) -> MSLibraryType {
        switch collectionType?.lowercased() {
        case "movies": .movies
        case "tvshows": .shows
        case "music": .music
        case "photos", "homevideos": .photos
        case nil, "", "mixed", "folders": .mixed
        default: .other
        }
    }

    static func library(_ v: JFItem) -> MSLibrary {
        MSLibrary(id: v.Id, title: v.Name ?? "Library", type: libraryType(v.CollectionType), itemCount: v.ChildCount,
                  art: imagePath(v.Id, "Primary", tag: v.ImageTags?["Primary"]), updatedAt: realDate(v.DateLastMediaAdded))
    }

    // MARK: Items

    static func kind(_ type: String?) -> MSItem.Kind {
        switch type {
        case "Movie": .movie
        case "Series": .show
        case "Season": .season
        case "Episode": .episode
        case "MusicArtist": .artist
        case "MusicAlbum": .album
        case "Audio": .track
        case "BoxSet": .collection
        case "Playlist": .playlist
        case "Video", "MusicVideo", "Trailer": .video
        default: .other
        }
    }

    static func item(_ j: JFItem, libraryID: String? = nil, segments: [JFMediaSegment] = []) -> MSItem {
        let k = kind(j.Type)
        let ud = j.UserData
        let duration = seconds(j.RunTimeTicks)

        // Artwork with sensible fallbacks to the parent.
        var thumb = imagePath(j.Id, "Primary", tag: j.ImageTags?["Primary"])
        if thumb == nil, k == .season { thumb = imagePath(j.SeriesId, "Primary", tag: j.SeriesPrimaryImageTag) }
        if thumb == nil, k == .track { thumb = imagePath(j.AlbumId, "Primary", tag: j.AlbumPrimaryImageTag) }
        var art = imagePath(j.Id, "Backdrop", tag: j.BackdropImageTags?.first, index: 0)
        if art == nil { art = imagePath(j.ParentBackdropItemId, "Backdrop", tag: j.ParentBackdropImageTags?.first, index: 0) }
        let logo = imagePath(j.Id, "Logo", tag: j.ImageTags?["Logo"]) ?? imagePath(j.ParentLogoItemId, "Logo", tag: j.ParentLogoImageTag)

        // Watch state.
        var viewCount = ud?.PlayCount ?? 0
        if ud?.Played == true, viewCount == 0 { viewCount = 1 }
        if ud?.Played == false, k != .show, k != .season, k != .album { viewCount = 0 }
        let resume = seconds(ud?.PlaybackPositionTicks).flatMap { $0 > 0 ? $0 : nil }
        var leafCount: Int?
        var viewedLeaf: Int?
        switch k {
        case .show, .season, .album, .artist, .collection, .playlist:
            leafCount = j.RecursiveItemCount ?? (k == .season || k == .album ? j.ChildCount : nil)
            if let leaf = leafCount, let unplayed = ud?.UnplayedItemCount { viewedLeaf = max(0, leaf - unplayed) }
            else if let leaf = leafCount, ud?.Played == true { viewedLeaf = leaf }
        default: break
        }

        // Hierarchy.
        var parentID: String?, parentTitle: String?, grandparentID: String?, grandparentTitle: String?
        var grandparentThumb: String?, grandparentArt: String?
        switch k {
        case .episode:
            parentID = j.SeasonId ?? j.ParentId; parentTitle = j.SeasonName
            grandparentID = j.SeriesId; grandparentTitle = j.SeriesName
            grandparentThumb = imagePath(j.SeriesId, "Primary", tag: j.SeriesPrimaryImageTag)
            grandparentArt = imagePath(j.ParentBackdropItemId, "Backdrop", tag: j.ParentBackdropImageTags?.first, index: 0)
        case .season:
            parentID = j.SeriesId ?? j.ParentId; parentTitle = j.SeriesName
        case .track:
            parentID = j.AlbumId ?? j.ParentId; parentTitle = j.Album
            grandparentID = j.AlbumArtists?.first?.Id ?? j.ArtistItems?.first?.Id
            grandparentTitle = j.AlbumArtist ?? j.AlbumArtists?.first?.Name
        case .album:
            parentID = j.AlbumArtists?.first?.Id ?? j.ParentId; parentTitle = j.AlbumArtist ?? j.AlbumArtists?.first?.Name
        default:
            parentID = j.ParentId
        }

        let people = j.People ?? []
        let directors = people.filter { $0.Type == "Director" }.compactMap(\.Name)
        let cast = people.filter { $0.Type == "Actor" || $0.Type == "GuestStar" }.compactMap { p -> MSPerson? in
            guard let name = p.Name else { return nil }
            return MSPerson(id: p.Id ?? name, name: name, role: p.Role, thumb: imagePath(p.Id, "Primary", tag: p.PrimaryImageTag))
        }

        let sources = (j.MediaSources ?? []).map { Self.media($0, item: j) }
        let chapterMarkers = chapters(j.Chapters ?? [], duration: duration)
        var markers = segmentMarkers(segments)
        if markers.isEmpty { markers = embyMarkers(j.Chapters ?? [], duration: duration) }

        var userRating = ud?.Rating
        if userRating == nil, ud?.IsFavorite == true { userRating = 10 }

        return MSItem(
            id: j.Id, kind: k, title: j.Name ?? "", sortTitle: j.SortName, originalTitle: j.OriginalTitle,
            year: j.ProductionYear, summary: j.Overview, tagline: j.Taglines?.first, contentRating: j.OfficialRating,
            audienceRating: j.CommunityRating, criticRating: j.CriticRating.map { $0 / 10 }, userRating: userRating,
            duration: duration, addedAt: realDate(j.DateCreated), releaseDate: realDate(j.PremiereDate),
            genres: j.Genres ?? [], studio: j.Studios?.first?.Name, directors: directors, cast: cast,
            ids: ExternalIDs.parse(providerIDs: j.ProviderIds ?? [:]),
            thumb: thumb, art: art, logo: logo, resumePosition: resume, viewCount: viewCount,
            lastViewedAt: realDate(ud?.LastPlayedDate), childCount: j.ChildCount, leafCount: leafCount,
            viewedLeafCount: viewedLeaf, index: j.IndexNumber, parentIndex: j.ParentIndexNumber,
            parentID: parentID, parentTitle: parentTitle, grandparentID: grandparentID, grandparentTitle: grandparentTitle,
            grandparentThumb: grandparentThumb, grandparentArt: grandparentArt, libraryID: libraryID,
            media: sources, markers: markers, chapters: chapterMarkers)
    }

    // MARK: Media

    static func media(_ s: JFMediaSource, item: JFItem) -> MSMedia {
        let sourceID = s.Id ?? item.Id
        let streams = (s.MediaStreams ?? []).compactMap { stream($0, source: s) }
        let video = streams.first { $0.type == .video }
        let audio = streams.first { $0.type == .audio && $0.isSelected } ?? streams.first { $0.type == .audio }
        let duration = seconds(s.RunTimeTicks ?? item.RunTimeTicks)
        let part = MSPart(id: sourceID, file: s.Path, size: s.Size, container: s.Container, duration: duration, streams: streams)
        return MSMedia(id: sourceID, name: s.Name, bitrate: s.Bitrate.map { $0 / 1000 }, width: video?.width, height: video?.height,
                       container: s.Container?.lowercased(), videoCodec: video?.codec, audioCodec: audio?.codec,
                       audioChannels: audio?.channels, duration: duration, parts: [part])
    }

    static func subtitleCodec(_ c: String) -> String {
        switch c.lowercased() {
        case "subrip": "srt"
        case "vtt": "webvtt"
        case "ssa": "ssa"
        default: c.lowercased()
        }
    }

    static func stream(_ m: JFMediaStream, source: JFMediaSource) -> MSStream? {
        let type: MSStreamType
        switch m.Type?.lowercased() {
        case "video": type = .video
        case "audio": type = .audio
        case "subtitle": type = .subtitle
        default: return nil // Data, EmbeddedImage, attachments
        }
        let idx = m.Index ?? 0
        var codec = (m.Codec ?? "unknown").lowercased()
        if type == .subtitle { codec = subtitleCodec(codec) }
        let selected: Bool = switch type {
        case .audio: source.DefaultAudioStreamIndex.map { $0 == idx } ?? (m.IsDefault ?? false)
        case .subtitle: source.DefaultSubtitleStreamIndex.map { $0 == idx } ?? false
        case .video: true
        }
        let atmosText = [m.Profile, m.Title, m.DisplayTitle].compactMap { $0?.lowercased() }
        let isAtmos = type == .audio && (atmosText.contains { $0.contains("atmos") }
            || m.AudioSpatialFormat?.lowercased().contains("atmos") == true)
        let isExternal = m.IsExternal ?? false
        let language = m.LocalizedLanguage ?? m.Language.flatMap { Locale(identifier: "en").localizedString(forLanguageCode: $0) }
        return MSStream(
            id: String(idx), type: type, index: idx, codec: codec, profile: m.Profile,
            language: language, languageCode: m.Language, title: m.Title,
            displayTitle: m.DisplayTitle ?? [language, codec.uppercased()].compactMap { $0 }.joined(separator: " "),
            channels: m.Channels, bitrate: m.BitRate.map { $0 / 1000 },
            isDefault: m.IsDefault ?? false, isForced: m.IsForced ?? false,
            isHearingImpaired: m.IsHearingImpaired ?? (m.Title?.lowercased().contains("sdh") ?? false),
            isSelected: selected, isExternal: isExternal,
            externalURLPath: type == .subtitle ? m.DeliveryUrl : nil,
            width: type == .video ? m.Width : nil, height: type == .video ? m.Height : nil,
            bitDepth: type == .video ? m.BitDepth : nil,
            frameRate: type == .video ? (m.RealFrameRate ?? m.AverageFrameRate) : nil,
            dynamicRange: type == .video ? dynamicRange(m) : nil,
            doviProfile: type == .video ? m.DvProfile : nil, isAtmos: isAtmos)
    }

    /// Jellyfin `VideoRangeType` (SDR, HDR10, HDR10Plus, HLG, DOVI, DOVIWithHDR10…), Emby `ExtendedVideoType`
    /// (Hdr10, Hdr10Plus, HyperLogGamma, DolbyVision) and `VideoRange` ("HDR 10"…), then the transfer function.
    static func dynamicRange(_ m: JFMediaStream) -> MSDynamicRange {
        let candidates = [m.VideoRangeType, m.ExtendedVideoType, m.ExtendedVideoSubType, m.VideoRange]
            .compactMap { $0?.lowercased().replacingOccurrences(of: " ", with: "") }
            .filter { !$0.isEmpty && $0 != "unknown" && $0 != "none" }
        for c in candidates {
            if c.hasPrefix("dovi") || c.contains("dolbyvision") { return .dolbyVision }
            if c.contains("hdr10plus") || c.contains("hdr10+") { return .hdr10Plus }
            if c.contains("hlg") || c.contains("hyperloggamma") { return .hlg }
            if c.contains("hdr") { return .hdr10 }
            if c == "sdr" { return .sdr }
        }
        if m.DvProfile != nil { return .dolbyVision }
        switch m.ColorTransfer?.lowercased() {
        case "smpte2084": return .hdr10
        case "arib-std-b67": return .hlg
        default: return .sdr
        }
    }

    // MARK: Markers

    static func chapters(_ chapters: [JFChapter], duration: TimeInterval?) -> [MSMarker] {
        let real = chapters.filter { ($0.MarkerType ?? "Chapter") == "Chapter" }
        return real.enumerated().map { i, c in
            let start = seconds(c.StartPositionTicks) ?? 0
            let end = i + 1 < real.count ? (seconds(real[i + 1].StartPositionTicks) ?? start) : (duration ?? start)
            return MSMarker(type: .chapter, start: start, end: end, title: c.Name)
        }
    }

    /// Jellyfin 10.10+ media segments.
    static func segmentMarkers(_ segments: [JFMediaSegment]) -> [MSMarker] {
        segments.compactMap { s in
            let type: MSMarkerType
            switch s.Type?.lowercased() {
            case "intro": type = .intro
            case "outro": type = .credits
            case "commercial": type = .commercial
            default: return nil // Preview, Recap, Unknown
            }
            guard let start = seconds(s.StartTicks), let end = seconds(s.EndTicks), end > start else { return nil }
            return MSMarker(type: type, start: start, end: end, title: s.Type)
        }.sorted { $0.start < $1.start }
    }

    /// Emby stores intro/credits detection as chapter marker types.
    static func embyMarkers(_ chapters: [JFChapter], duration: TimeInterval?) -> [MSMarker] {
        var out: [MSMarker] = []
        var introStart: TimeInterval?
        for c in chapters {
            let t = seconds(c.StartPositionTicks) ?? 0
            switch c.MarkerType {
            case "IntroStart": introStart = t
            case "IntroEnd":
                if let s = introStart, t > s { out.append(MSMarker(type: .intro, start: s, end: t, title: "Intro")) }
                introStart = nil
            case "CreditsStart":
                if let d = duration, d > t { out.append(MSMarker(type: .credits, start: t, end: d, title: "Credits")) }
            default: break
            }
        }
        return out
    }

    // MARK: Users and sessions

    static func user(_ u: JFUser) -> MSUser {
        MSUser(id: u.Id, name: u.Name ?? "User",
               thumb: u.PrimaryImageTag.map { "Users/\(u.Id)/Images/Primary?tag=\($0)" },
               isAdmin: u.Policy?.IsAdministrator ?? false,
               requiresPIN: u.HasPassword ?? u.HasConfiguredPassword ?? false)
    }

    static func session(_ s: JFSessionInfo) -> MSSession? {
        guard let now = s.NowPlayingItem else { return nil }
        let ps = s.PlayState
        let ti = s.TranscodingInfo
        let decision: String
        var video: String?, audio: String?, container: String?
        switch ps?.PlayMethod {
        case "DirectPlay", nil:
            decision = "directplay"; video = "directplay"; audio = "directplay"; container = "directplay"
        default:
            video = ti?.IsVideoDirect == false ? "transcode" : "copy"
            audio = ti?.IsAudioDirect == false ? "transcode" : "copy"
            container = "transcode"
            // As before: re-encoding the video is what makes it a transcode (audio conversion stays a direct stream).
            decision = video == "transcode" ? "transcode" : "copy"
        }
        var reasons = transcodeReasons(ti?.TranscodeReasons)
        if reasons.isEmpty, decision != "directplay" {
            if video == "transcode" { reasons.append("Video: → \(ti?.VideoCodec?.uppercased() ?? "?")") }
            if audio == "transcode" { reasons.append("Audio: → \(ti?.AudioCodec?.uppercased() ?? "?")") }
            if let c = ti?.Container, video != "transcode", audio != "transcode" { reasons.append("Container: → \(c.uppercased())") }
        }
        let device = [s.Client, s.ApplicationVersion].compactMap { $0 }.joined(separator: " ")
        let host = s.RemoteEndPoint.map { $0.split(separator: ":").first.map(String.init) ?? $0 }
        return MSSession(id: s.Id ?? UUID().uuidString, user: s.UserName ?? "",
                         userThumb: s.UserId.flatMap { uid in s.UserPrimaryImageTag.map { "Users/\(uid)/Images/Primary?tag=\($0)" } },
                         player: s.DeviceName ?? s.Client ?? "", device: device.isEmpty ? nil : device, item: item(now),
                         state: ps?.IsPaused == true ? "paused" : "playing", position: seconds(ps?.PositionTicks) ?? 0,
                         decision: decision, bandwidthKbps: ti?.Bitrate.map { $0 / 1000 },
                         videoDecision: video, audioDecision: audio, containerDecision: container, transcodeReasons: reasons,
                         isLocal: host.map(isPrivateAddress))
    }

    /// "VideoCodecNotSupported" → "Video codec not supported".
    static func transcodeReasons(_ v: JSONValue?) -> [String] {
        let raw: [String]
        if let a = v?.arrayValue { raw = a.compactMap(\.stringValue) }
        else if let s = v?.stringValue { raw = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        else { raw = [] }
        return raw.filter { !$0.isEmpty }.map { name in
            var words: [String] = []
            for ch in name {
                if ch.isUppercase, !(words.last?.isEmpty ?? true) { words.append("") }
                if words.isEmpty { words.append("") }
                words[words.count - 1].append(ch)
            }
            let sentence = words.map { $0.lowercased() }.joined(separator: " ")
            return sentence.prefix(1).uppercased() + sentence.dropFirst()
        }
    }

    static func isPrivateAddress(_ host: String) -> Bool {
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "127.0.0.1" || h == "::1" || h.hasPrefix("10.") || h.hasPrefix("192.168.") || h.hasPrefix("fe80") || h.hasPrefix("fd") { return true }
        if h.hasPrefix("172."), let second = h.split(separator: ".").dropFirst().first.flatMap({ Int($0) }) { return (16...31).contains(second) }
        return false
    }

    // MARK: WebSocket messages

    /// Parses one `/socket` (Jellyfin) or `/embywebsocket` (Emby) message.
    static func events(from data: Data) -> [MSEvent] {
        guard let msg = try? JSONCoding.decoder.decode(JSONValue.self, from: data),
              let type = msg["MessageType"]?.stringValue else { return [] }
        var payload = msg["Data"]
        // Emby sends some payloads as JSON strings.
        if let s = payload?.stringValue, let d = s.data(using: .utf8), let inner = try? JSONCoding.decoder.decode(JSONValue.self, from: d),
           inner.objectValue != nil || inner.arrayValue != nil { payload = inner }
        func ids(_ key: String) -> [String] { payload?[key]?.arrayValue?.compactMap(\.stringValue) ?? [] }
        switch type {
        case "LibraryChanged":
            var out: [MSEvent] = []
            out += ids("ItemsAdded").map { .itemAdded(id: $0) }
            out += ids("ItemsUpdated").map { .itemUpdated(id: $0) }
            out += ids("ItemsRemoved").map { .itemRemoved(id: $0) }
            let folders = Array(Set(ids("CollectionFolders") + ids("FoldersAddedTo") + ids("FoldersRemovedFrom")))
            if folders.isEmpty { out.append(.libraryUpdated(libraryID: nil)) }
            else { out += folders.sorted().map { .libraryUpdated(libraryID: $0) } }
            return out
        case "UserDataChanged":
            let list = payload?["UserDataList"]?.arrayValue ?? []
            return list.flatMap { ud -> [MSEvent] in
                guard let id = ud["ItemId"]?.stringValue else { return [] }
                var e: [MSEvent] = [.itemUpdated(id: id)]
                if let t = ud["PlaybackPositionTicks"]?.int64Value, t > 0 {
                    e.append(.playbackProgress(itemID: id, position: Double(t) / ticksPerSecond))
                }
                return e
            }
        case "Sessions", "PlaybackStart", "PlaybackStopped", "SessionEnded":
            return [.sessionsChanged]
        default:
            return []
        }
    }
}
