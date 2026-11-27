import Foundation

// MARK: - Jellyfin / Emby wire models
//
// Both servers share the MediaBrowser API (Jellyfin forked Emby 3.5), so one set of DTOs covers
// both. Property names mirror the PascalCase JSON keys; everything is optional because fields vary
// by server, version and the `Fields=` requested.

// swiftlint:disable identifier_name

/// Which product a MediaBrowser-family server is.
public enum JellyfinFlavor: String, Codable, Sendable, Hashable {
    case jellyfin, emby

    public var kind: ServiceKind { self == .jellyfin ? .jellyfin : .emby }
    public var productName: String { self == .jellyfin ? "Jellyfin" : "Emby" }

    /// Query parameter carrying the access token in URLs handed to players (streams, sockets).
    /// Jellyfin 10.11+ only accepts `ApiKey`; Emby only `api_key`.
    var tokenQueryName: String { self == .jellyfin ? "ApiKey" : "api_key" }

    public init?(kind: ServiceKind) {
        switch kind {
        case .jellyfin: self = .jellyfin
        case .emby: self = .emby
        default: return nil
        }
    }

    /// Detects the flavor from `/System/Info/Public`'s `ProductName`.
    public init?(productName: String?) {
        guard let p = productName?.lowercased() else { return nil }
        if p.contains("jellyfin") { self = .jellyfin } else if p.contains("emby") { self = .emby } else { return nil }
    }
}

public struct JFPublicSystemInfo: Codable, Sendable, Hashable {
    public var LocalAddress: String?
    public var ServerName: String?
    public var Version: String?
    public var ProductName: String?
    public var OperatingSystem: String?
    public var Id: String?
    public var StartupWizardCompleted: Bool?
    /// Emby only (Jellyfin sends a single `LocalAddress`).
    public var LocalAddresses: [String]?
    public var RemoteAddresses: [String]?

    /// Jellyfin always sends `ProductName` ("Jellyfin Server"); Emby 4.x omits it and sends `LocalAddresses` instead.
    public var flavor: JellyfinFlavor? {
        if let f = JellyfinFlavor(productName: ProductName) { return f }
        if ProductName == nil, LocalAddresses != nil || RemoteAddresses != nil, Id != nil { return .emby }
        return nil
    }
}

struct JFQueryResult<T: Decodable & Sendable>: Decodable, Sendable {
    var Items: [T]?
    var TotalRecordCount: Int?
    var StartIndex: Int?
}

struct JFUserPolicy: Decodable, Sendable, Hashable {
    var IsAdministrator: Bool?
    var IsDisabled: Bool?
    var IsHidden: Bool?
}

struct JFUser: Decodable, Sendable, Hashable {
    var Id: String
    var Name: String?
    var ServerId: String?
    var PrimaryImageTag: String?
    var HasPassword: Bool?
    var HasConfiguredPassword: Bool?
    var Policy: JFUserPolicy?
}

struct JFAuthResult: Decodable, Sendable {
    var User: JFUser?
    var AccessToken: String?
    var ServerId: String?
    var SessionInfo: JFSessionInfo?
}

struct JFQuickConnectResult: Decodable, Sendable {
    var Authenticated: Bool?
    var Secret: String?
    var Code: String?
}

struct JFUserData: Decodable, Sendable, Hashable {
    var PlaybackPositionTicks: Int64?
    var PlayCount: Int?
    var IsFavorite: Bool?
    var Played: Bool?
    var LastPlayedDate: Date?
    var UnplayedItemCount: Int?
    var PlayedPercentage: Double?
    var Rating: Double?
    var Likes: Bool?
    var ItemId: String?
}

struct JFPerson: Decodable, Sendable, Hashable {
    var Id: String?
    var Name: String?
    var Role: String?
    var `Type`: String?
    var PrimaryImageTag: String?
}

struct JFNameId: Decodable, Sendable, Hashable {
    var Name: String?
    var Id: String?
}

struct JFChapter: Decodable, Sendable, Hashable {
    var StartPositionTicks: Int64?
    var Name: String?
    /// Emby: Chapter, IntroStart, IntroEnd, CreditsStart.
    var MarkerType: String?
}

struct JFMediaStream: Decodable, Sendable, Hashable {
    var Codec: String?
    var CodecTag: String?
    var Language: String?
    var LocalizedLanguage: String?
    var Title: String?
    var DisplayTitle: String?
    var `Type`: String?
    var Index: Int?
    var Profile: String?
    var Channels: Int?
    var ChannelLayout: String?
    var BitRate: Int?
    var BitDepth: Int?
    var Width: Int?
    var Height: Int?
    var RealFrameRate: Double?
    var AverageFrameRate: Double?
    var IsDefault: Bool?
    var IsForced: Bool?
    var IsHearingImpaired: Bool?
    var IsExternal: Bool?
    var IsTextSubtitleStream: Bool?
    var SupportsExternalStream: Bool?
    var DeliveryUrl: String?
    var DeliveryMethod: String?
    var Path: String?
    // HDR
    var VideoRange: String?
    var VideoRangeType: String?
    var ColorTransfer: String?
    var DvProfile: Int?
    var DvVersionMajor: Int?
    // Emby
    var ExtendedVideoType: String?
    var ExtendedVideoSubType: String?
    var AudioSpatialFormat: String?
}

struct JFMediaSource: Decodable, Sendable, Hashable {
    var Id: String?
    var Name: String?
    var Path: String?
    var Container: String?
    var Size: Int64?
    var Bitrate: Int?
    var RunTimeTicks: Int64?
    var MediaStreams: [JFMediaStream]?
    var SupportsDirectPlay: Bool?
    var SupportsDirectStream: Bool?
    var SupportsTranscoding: Bool?
    var TranscodingUrl: String?
    var TranscodingSubProtocol: String?
    var TranscodingContainer: String?
    var DirectStreamUrl: String?
    var DefaultAudioStreamIndex: Int?
    var DefaultSubtitleStreamIndex: Int?
    var ETag: String?
}

struct JFTrickplayInfo: Decodable, Sendable, Hashable {
    var Width: Int?
    var Height: Int?
    var TileWidth: Int?
    var TileHeight: Int?
    var ThumbnailCount: Int?
    var Interval: Int?
}

struct JFItem: Decodable, Sendable, Hashable {
    var Id: String
    var Name: String?
    var OriginalTitle: String?
    var SortName: String?
    var `Type`: String?
    var CollectionType: String?
    var MediaType: String?
    var IsFolder: Bool?
    var ServerId: String?
    var Overview: String?
    var Taglines: [String]?
    var OfficialRating: String?
    var CommunityRating: Double?
    var CriticRating: Double?
    var ProductionYear: Int?
    var PremiereDate: Date?
    var DateCreated: Date?
    var DateLastMediaAdded: Date?
    var RunTimeTicks: Int64?
    var Genres: [String]?
    var Studios: [JFNameId]?
    var People: [JFPerson]?
    var ProviderIds: [String: String]?
    var UserData: JFUserData?
    var ChildCount: Int?
    var RecursiveItemCount: Int?
    var IndexNumber: Int?
    var ParentIndexNumber: Int?
    var ParentId: String?
    var SeriesId: String?
    var SeriesName: String?
    var SeasonId: String?
    var SeasonName: String?
    var SeriesPrimaryImageTag: String?
    var Album: String?
    var AlbumId: String?
    var AlbumPrimaryImageTag: String?
    var AlbumArtist: String?
    var AlbumArtists: [JFNameId]?
    var ArtistItems: [JFNameId]?
    var ImageTags: [String: String]?
    var BackdropImageTags: [String]?
    var ParentBackdropItemId: String?
    var ParentBackdropImageTags: [String]?
    var ParentLogoItemId: String?
    var ParentLogoImageTag: String?
    var ParentThumbItemId: String?
    var ParentThumbImageTag: String?
    var MediaSources: [JFMediaSource]?
    var MediaStreams: [JFMediaStream]?
    var Chapters: [JFChapter]?
    var Trickplay: [String: [String: JFTrickplayInfo]]?
    var Container: String?
    var Path: String?
    var Width: Int?
    var Height: Int?
}

struct JFPlayState: Decodable, Sendable, Hashable {
    var PositionTicks: Int64?
    var IsPaused: Bool?
    var PlayMethod: String?
    var MediaSourceId: String?
}

struct JFTranscodingInfo: Decodable, Sendable, Hashable {
    var IsVideoDirect: Bool?
    var IsAudioDirect: Bool?
    var Bitrate: Int?
    var VideoCodec: String?
    var AudioCodec: String?
    var Container: String?
    /// An array of reason names on current servers, a comma-separated string on some older ones.
    var TranscodeReasons: JSONValue?
}

struct JFSessionInfo: Decodable, Sendable, Hashable {
    var Id: String?
    var UserId: String?
    var UserName: String?
    var UserPrimaryImageTag: String?
    var Client: String?
    var ApplicationVersion: String?
    var DeviceName: String?
    var DeviceId: String?
    var RemoteEndPoint: String?
    var NowPlayingItem: JFItem?
    var PlayState: JFPlayState?
    var TranscodingInfo: JFTranscodingInfo?
}

struct JFPlaybackInfoResponse: Decodable, Sendable {
    var MediaSources: [JFMediaSource]?
    var PlaySessionId: String?
    var ErrorCode: String?
}

struct JFMediaSegment: Decodable, Sendable, Hashable {
    var Id: String?
    var ItemId: String?
    var `Type`: String?
    var StartTicks: Int64?
    var EndTicks: Int64?
}

struct JFSystemInfo: Decodable, Sendable {
    var ServerName: String?
    var Version: String?
    var ProductName: String?
    var Id: String?
    var OperatingSystem: String?
}

// swiftlint:enable identifier_name
