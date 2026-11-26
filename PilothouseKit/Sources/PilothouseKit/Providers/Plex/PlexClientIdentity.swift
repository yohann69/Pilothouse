import Foundation

/// How Pilothouse identifies itself to Plex (plex.tv and every Plex Media Server).
///
/// Plex ties sessions, devices and "now playing" entries to `X-Plex-Client-Identifier`, so it must be
/// stable per install. `standard` persists one in `UserDefaults`; tests pass their own.
public struct PlexClientIdentity: Sendable, Hashable {
    public var identifier: String
    public var product: String
    public var version: String
    public var platform: String
    public var platformVersion: String
    public var device: String
    public var deviceName: String

    public init(identifier: String, product: String = "Pilothouse", version: String = PlexClientIdentity.appVersion,
                platform: String = "macOS", platformVersion: String = PlexClientIdentity.osVersion,
                device: String = "Mac", deviceName: String = PlexClientIdentity.hostName) {
        self.identifier = identifier; self.product = product; self.version = version; self.platform = platform
        self.platformVersion = platformVersion; self.device = device; self.deviceName = deviceName
    }

    static let defaultsKey = "PlexClientIdentifier"

    /// The per-install identity (UUID created on first use and kept in `UserDefaults`).
    public static var standard: PlexClientIdentity {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: defaultsKey), !id.isEmpty { return PlexClientIdentity(identifier: id) }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: defaultsKey)
        return PlexClientIdentity(identifier: id)
    }

    public static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0"
    }
    public static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion)"
    }
    /// The Mac's user-visible name ("Studio"), shown in Plex's device list.
    public static let hostName: String = Host.current().localizedName ?? "Mac"

    /// `X-Plex-*` identification as (name, value) pairs, usable as headers or query items.
    public var parameters: [(String, String)] {
        [("X-Plex-Client-Identifier", identifier), ("X-Plex-Product", product), ("X-Plex-Version", version),
         ("X-Plex-Platform", platform), ("X-Plex-Platform-Version", platformVersion), ("X-Plex-Device", device),
         ("X-Plex-Device-Name", deviceName)]
    }

    public var headers: [String: String] {
        Dictionary(parameters, uniquingKeysWith: { $1 })
    }
}
