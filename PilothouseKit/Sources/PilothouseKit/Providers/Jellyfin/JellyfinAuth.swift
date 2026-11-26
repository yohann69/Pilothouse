import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum JellyfinError: LocalizedError, Sendable, Equatable {
    case notSignedIn
    case quickConnectDisabled
    case quickConnectTimedOut
    case noPlayableSource(String)
    /// The server can only play this by re-encoding the video, and the caller did not allow it.
    case videoTranscodeRequired(reasons: [String])

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: "Not signed in to the media server."
        case .quickConnectDisabled: "Quick Connect is disabled on this server."
        case .quickConnectTimedOut: "Quick Connect code expired before it was approved."
        case .noPlayableSource(let s): "The server returned no playable source (\(s))."
        case .videoTranscodeRequired(let r): "The server would re-encode the video (\(r.joined(separator: ", ")))."
        }
    }
}

/// Result of a successful sign-in. Store `token` in `ServiceConfig.token` and `userID` in `ServiceConfig.userID`.
public struct JellyfinCredentials: Sendable, Hashable {
    public var token: String
    public var userID: String
    public var userName: String
    public var serverID: String?
}

/// A pending Quick Connect request: show `code` to the user, then poll with `secret`.
public struct JellyfinQuickConnect: Sendable, Hashable {
    public var code: String
    public var secret: String
}

/// Sign-in, Quick Connect and discovery for Jellyfin and Emby. None of these need a token.
public enum JellyfinAuth {
    static let clientName = "Pilothouse"
    static let deviceName = "Mac"
    static var clientVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0"
    }

    /// `MediaBrowser Client="Pilothouse", Device="Mac", DeviceId="…", Version="…"[, Token="…"]`.
    static func authorizationValue(deviceID: String, token: String?, userID: String? = nil) -> String {
        var parts = ["Client=\"\(clientName)\"", "Device=\"\(deviceName)\"", "DeviceId=\"\(deviceID)\"", "Version=\"\(clientVersion)\""]
        if let userID, !userID.isEmpty { parts.insert("UserId=\"\(userID)\"", at: 0) }
        if let token, !token.isEmpty { parts.append("Token=\"\(token)\"") }
        return "MediaBrowser " + parts.joined(separator: ", ")
    }

    /// Headers authenticating every request for the flavor.
    static func headers(flavor: JellyfinFlavor, deviceID: String, token: String?, userID: String?) -> [String: String] {
        switch flavor {
        case .jellyfin:
            // Jellyfin 10.11+ dropped X-Emby-Token; the Authorization header works on every version.
            return ["Authorization": authorizationValue(deviceID: deviceID, token: token)]
        case .emby:
            var h = ["X-Emby-Authorization": authorizationValue(deviceID: deviceID, token: nil, userID: userID)]
            if let token, !token.isEmpty { h["X-Emby-Token"] = token }
            return h
        }
    }

    static func flavor(of config: ServiceConfig) -> JellyfinFlavor { JellyfinFlavor(kind: config.kind) ?? .jellyfin }

    /// Emby serves its API under `/emby` (the root also works on recent versions, the prefix works everywhere).
    static func pathPrefix(flavor: JellyfinFlavor, config: ServiceConfig) -> String {
        guard flavor == .emby else { return "" }
        let path = ServiceConfig.normalize(config.url)?.path.lowercased() ?? ""
        return path.hasSuffix("/emby") ? "" : "/emby"
    }

    static func anonymousClient(_ config: ServiceConfig) -> (HTTPClient, String) {
        let f = flavor(of: config)
        return (HTTPClient(config: config, authHeaders: headers(flavor: f, deviceID: config.id.uuidString, token: nil, userID: nil)),
                pathPrefix(flavor: f, config: config))
    }

    // MARK: Public info and discovery

    /// `GET /System/Info/Public` (no authentication).
    public static func publicInfo(_ config: ServiceConfig) async throws -> JFPublicSystemInfo {
        let (http, prefix) = anonymousClient(config)
        return try await http.decode(JFPublicSystemInfo.self, .get, prefix + "/System/Info/Public")
    }

    /// Fingerprints a host for network discovery: returns the flavor when `/System/Info/Public` answers with
    /// `ProductName` "Jellyfin Server" or "Emby Server".
    public static func fingerprint(host: String, port: Int, timeout: TimeInterval = 3) async -> JellyfinFlavor? {
        let h = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        for path in ["/System/Info/Public", "/emby/System/Info/Public"] {
            guard let url = URL(string: "http://\(h):\(port)\(path)") else { return nil }
            var req = URLRequest(url: url, timeoutInterval: timeout)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let info = try? JSONCoding.decoder.decode(JFPublicSystemInfo.self, from: data) else { continue }
            if let f = info.flavor { return f }
        }
        return nil
    }

    // MARK: Users

    /// Users shown on the sign-in screen (`/Users/Public`; empty when the server hides them).
    public static func publicUsers(_ config: ServiceConfig) async throws -> [MSUser] {
        let (http, prefix) = anonymousClient(config)
        return try await http.decode([JFUser].self, .get, prefix + "/Users/Public").map(JellyfinMapper.user)
    }

    // MARK: Password sign-in

    /// `POST /Users/AuthenticateByName`.
    public static func authenticate(_ config: ServiceConfig, username: String, password: String) async throws -> JellyfinCredentials {
        let (http, prefix) = anonymousClient(config)
        let body: JSONValue = ["Username": .string(username), "Pw": .string(password), "Password": .string(password)]
        do {
            let r = try await http.decode(JFAuthResult.self, .post, prefix + "/Users/AuthenticateByName", body: try .encode(body))
            return try credentials(r)
        } catch APIError.unauthorized {
            throw APIError.loginFailed("Invalid username or password.")
        }
    }

    static func credentials(_ r: JFAuthResult) throws -> JellyfinCredentials {
        guard let token = r.AccessToken, !token.isEmpty, let user = r.User else { throw APIError.loginFailed("No access token returned.") }
        return JellyfinCredentials(token: token, userID: user.Id, userName: user.Name ?? "", serverID: r.ServerId ?? user.ServerId)
    }

    // MARK: Quick Connect (Jellyfin)

    public static func quickConnectEnabled(_ config: ServiceConfig) async throws -> Bool {
        let (http, prefix) = anonymousClient(config)
        let (data, _) = try await http.send(.get, prefix + "/QuickConnect/Enabled")
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
    }

    /// Starts a request: display `code` to the user (they approve it in another signed-in client).
    public static func quickConnectInitiate(_ config: ServiceConfig) async throws -> JellyfinQuickConnect {
        let (http, prefix) = anonymousClient(config)
        do {
            // POST on 10.9+, GET on older servers.
            let r: JFQuickConnectResult
            do { r = try await http.decode(JFQuickConnectResult.self, .post, prefix + "/QuickConnect/Initiate") }
            catch APIError.http(let status, _) where status == 404 || status == 405 {
                r = try await http.decode(JFQuickConnectResult.self, .get, prefix + "/QuickConnect/Initiate")
            }
            guard let code = r.Code, let secret = r.Secret else { throw APIError.decoding("Quick Connect: missing code") }
            return JellyfinQuickConnect(code: code, secret: secret)
        } catch APIError.unauthorized {
            throw JellyfinError.quickConnectDisabled
        }
    }

    /// `GET /QuickConnect/Connect?secret=` — true once the user approved the code.
    public static func quickConnectIsAuthorized(_ config: ServiceConfig, secret: String) async throws -> Bool {
        let (http, prefix) = anonymousClient(config)
        let r = try await http.decode(JFQuickConnectResult.self, .get, prefix + "/QuickConnect/Connect", query: [("secret", secret)])
        return r.Authenticated ?? false
    }

    /// `POST /Users/AuthenticateWithQuickConnect` once approved.
    public static func authenticate(_ config: ServiceConfig, quickConnectSecret secret: String) async throws -> JellyfinCredentials {
        let (http, prefix) = anonymousClient(config)
        let body: JSONValue = ["Secret": .string(secret)]
        let r = try await http.decode(JFAuthResult.self, .post, prefix + "/Users/AuthenticateWithQuickConnect", body: try .encode(body))
        return try credentials(r)
    }

    /// Full Quick Connect flow: initiates, reports the code, polls until approved (or `timeout`), then signs in.
    public static func quickConnect(_ config: ServiceConfig, pollInterval: Duration = .seconds(2), timeout: Duration = .seconds(300),
                                    onCode: @Sendable (String) async -> Void) async throws -> JellyfinCredentials {
        guard try await quickConnectEnabled(config) else { throw JellyfinError.quickConnectDisabled }
        let qc = try await quickConnectInitiate(config)
        await onCode(qc.code)
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if try await quickConnectIsAuthorized(config, secret: qc.secret) {
                return try await authenticate(config, quickConnectSecret: qc.secret)
            }
            try await Task.sleep(for: pollInterval)
        }
        throw JellyfinError.quickConnectTimedOut
    }
}
