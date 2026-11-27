import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - plex.tv account models

/// A sign-in PIN (`POST /api/v2/pins`). The user approves `code` at `PlexAuth.authURL(for:)`.
public struct PlexPin: Sendable, Hashable, Identifiable {
    public var id: Int
    public var code: String
    public var clientIdentifier: String?
    public var expiresAt: Date?
    /// Set once the user approved the PIN.
    public var authToken: String?
    public init(id: Int, code: String, clientIdentifier: String? = nil, expiresAt: Date? = nil, authToken: String? = nil) {
        self.id = id; self.code = code; self.clientIdentifier = clientIdentifier; self.expiresAt = expiresAt; self.authToken = authToken
    }
}

public struct PlexAccount: Sendable, Hashable {
    public var id: Int
    public var uuid: String
    public var username: String
    public var title: String
    public var email: String?
    public var thumb: String?
    public var authToken: String?
}

public struct PlexConnection: Sendable, Hashable {
    public var uri: String
    public var address: String
    public var port: Int
    public var scheme: String
    public var isLocal: Bool
    public var isRelay: Bool
    public var isIPv6: Bool
    public var url: URL? { URL(string: uri) }
}

/// A Plex Media Server the account can reach (`GET /api/v2/resources`).
public struct PlexServer: Sendable, Hashable, Identifiable {
    public var id: String              // machine identifier (clientIdentifier)
    public var name: String
    public var productVersion: String?
    public var platform: String?
    public var owned: Bool
    public var presence: Bool
    public var httpsRequired: Bool
    /// Token to use against this server (differs from the account token on shared servers).
    public var accessToken: String?
    public var connections: [PlexConnection]

    /// Best-first connection order: local direct, then remote direct, relays last; HTTPS before HTTP; IPv4 before IPv6.
    public var preferredConnections: [PlexConnection] {
        connections.sorted { a, b in
            func rank(_ c: PlexConnection) -> Int {
                (c.isRelay ? 100 : 0) + (c.isLocal ? 0 : 10) + (c.scheme == "https" ? 0 : 2) + (c.isIPv6 ? 1 : 0)
            }
            return rank(a) < rank(b)
        }
    }

    /// Probes every advertised address (in parallel) and returns primary/fallback URLs that actually answer.
    /// Servers often advertise addresses that only exist inside Docker or a VM, so preference order alone isn't enough.
    public func reachableURLs(token: String?, timeout: TimeInterval = 3) async -> (primary: String, fallback: String)? {
        let candidates = preferredConnections
        let ok: [Int] = await withTaskGroup(of: Int?.self) { g in
            for (i, c) in candidates.enumerated() {
                g.addTask { await Self.answers(c.uri, token: token, timeout: timeout) ? i : nil }
            }
            var out: [Int] = []
            for await i in g { if let i { out.append(i) } }
            return out.sorted()
        }
        let live = ok.map { candidates[$0] }
        guard let first = live.first else { return nil }
        let fallback = live.first { $0.isLocal != first.isLocal }?.uri ?? candidates.first { !$0.isLocal && !$0.isRelay }?.uri ?? ""
        return (first.uri, fallback)
    }

    static func answers(_ uri: String, token: String?, timeout: TimeInterval) async -> Bool {
        guard let url = URL(string: uri)?.appending(path: "identity") else { return false }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { req.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        guard let (_, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else { return false }
        return (200..<500).contains(http.statusCode) && http.statusCode != 404
    }

    /// Primary and fallback URLs for a `ServiceConfig` (best local, best remote), by preference only.
    public var suggestedURLs: (primary: String, fallback: String)? {
        let ordered = preferredConnections.filter { !$0.isRelay }
        guard let first = ordered.first ?? preferredConnections.first else { return nil }
        let fallback = ordered.first { $0.isLocal != first.isLocal }?.uri ?? ""
        return (first.uri, fallback)
    }
}

/// A Plex Home member (`GET /api/v2/home/users`).
public struct PlexHomeUser: Sendable, Hashable, Identifiable {
    public var id: Int
    public var uuid: String
    public var title: String
    public var username: String?
    public var thumb: String?
    public var isAdmin: Bool
    public var isGuest: Bool
    public var isRestricted: Bool
    /// The user has a PIN that must be given to switch to them.
    public var isProtected: Bool

    public var msUser: MSUser { MSUser(id: uuid, name: title, thumb: thumb, isAdmin: isAdmin, requiresPIN: isProtected) }
}

// MARK: - PlexAuth

/// plex.tv sign-in (PIN flow), server discovery and Plex Home user switching.
///
/// Every endpoint base is injectable so the flow can be unit-tested against a stub.
public final class PlexAuth: Sendable {
    public let client: PlexClientIdentity
    public let plexTV: URL
    public let appURL: URL
    private let session: URLSession

    public init(client: PlexClientIdentity = .standard,
                plexTV: URL = URL(string: "https://plex.tv")!,
                appURL: URL = URL(string: "https://app.plex.tv")!,
                session: URLSession = .shared) {
        self.client = client; self.plexTV = plexTV; self.appURL = appURL; self.session = session
    }

    // MARK: PIN flow

    /// Step 1: ask plex.tv for a strong PIN.
    public func createPin() async throws -> PlexPin {
        let json = try await request(.post, "/api/v2/pins", query: [("strong", "true")])
        return try Self.pin(from: json)
    }

    /// Step 2: page the user opens in a browser to approve the PIN.
    public func authURL(for pin: PlexPin) -> URL {
        var s = appURL.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        let params = [("clientID", client.identifier), ("code", pin.code)]
            .map { "\($0.0)=\(QueryEncoding.encode($0.1))" }.joined(separator: "&")
        return URL(string: "\(s)/auth#?\(params)&context%5Bdevice%5D%5Bproduct%5D=\(QueryEncoding.encode(client.product))")!
    }

    /// Current state of a PIN (`authToken` is set once approved).
    public func checkPin(_ id: Int) async throws -> PlexPin {
        let json = try await request(.get, "/api/v2/pins/\(id)")
        return try Self.pin(from: json)
    }

    /// Step 3: poll until the user approves (returns the account token), the PIN expires, `timeout` elapses
    /// or the task is cancelled (throws `CancellationError`).
    public func waitForToken(pin: PlexPin, interval: Duration = .seconds(1), timeout: Duration = .seconds(600)) async throws -> String {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            try Task.checkCancellation()
            do {
                let current = try await checkPin(pin.id)
                if let token = current.authToken, !token.isEmpty { return token }
                if let exp = current.expiresAt, exp < Date() { throw APIError.loginFailed("The Plex code expired. Start again.") }
            } catch APIError.http(let status, _) where status == 404 {
                throw APIError.loginFailed("The Plex code expired. Start again.")
            }
            if clock.now.advanced(by: interval) > deadline { throw APIError.loginFailed("Timed out waiting for Plex sign-in.") }
            try await Task.sleep(for: interval)
        }
    }

    // MARK: Account & servers

    public func account(token: String) async throws -> PlexAccount {
        let j = try await request(.get, "/api/v2/user", token: token)
        return PlexAccount(id: j["id"]?.intValue ?? 0, uuid: j["uuid"]?.stringValue ?? "",
                           username: j["username"]?.stringValue ?? "", title: j["title"]?.stringValue ?? j["username"]?.stringValue ?? "",
                           email: j["email"]?.stringValue, thumb: j["thumb"]?.stringValue, authToken: j["authToken"]?.stringValue)
    }

    /// Media servers available to the account, with connections and per-server access tokens.
    public func servers(token: String) async throws -> [PlexServer] {
        let json = try await request(.get, "/api/v2/resources", query: [("includeHttps", "1"), ("includeRelay", "0"), ("includeIPv6", "1")], token: token)
        return Self.servers(from: json)
    }

    static func servers(from json: JSONValue) -> [PlexServer] {
        (json.arrayValue ?? []).compactMap { r -> PlexServer? in
            let provides = r["provides"]?.stringValue ?? ""
            guard provides.split(separator: ",").contains("server") else { return nil }
            let conns = (r["connections"]?.arrayValue ?? []).compactMap { c -> PlexConnection? in
                guard let uri = c["uri"]?.stringValue else { return nil }
                return PlexConnection(uri: uri, address: c["address"]?.stringValue ?? "", port: c["port"]?.intValue ?? 32400,
                                      scheme: c["protocol"]?.stringValue ?? (uri.hasPrefix("https") ? "https" : "http"),
                                      isLocal: c["local"]?.boolValue ?? false, isRelay: c["relay"]?.boolValue ?? false,
                                      isIPv6: c["IPv6"]?.boolValue ?? false)
            }
            return PlexServer(id: r["clientIdentifier"]?.stringValue ?? "", name: r["name"]?.stringValue ?? "Plex",
                              productVersion: r["productVersion"]?.stringValue, platform: r["platform"]?.stringValue,
                              owned: r["owned"]?.boolValue ?? false, presence: r["presence"]?.boolValue ?? false,
                              httpsRequired: r["httpsRequired"]?.boolValue ?? false, accessToken: r["accessToken"]?.stringValue,
                              connections: conns)
        }
    }

    // MARK: Plex Home

    public func homeUsers(token: String) async throws -> [PlexHomeUser] {
        let json = try await request(.get, "/api/v2/home/users", token: token)
        return Self.homeUsers(from: json)
    }

    static func homeUsers(from json: JSONValue) -> [PlexHomeUser] {
        let list = json.arrayValue ?? json["users"]?.arrayValue ?? []
        return list.map { u in
            PlexHomeUser(id: u["id"]?.intValue ?? 0, uuid: u["uuid"]?.stringValue ?? "",
                         title: u["title"]?.stringValue ?? u["username"]?.stringValue ?? "",
                         username: u["username"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
                         thumb: u["thumb"]?.stringValue, isAdmin: u["admin"]?.boolValue ?? false,
                         isGuest: u["guest"]?.boolValue ?? false, isRestricted: u["restricted"]?.boolValue ?? false,
                         isProtected: u["protected"]?.boolValue ?? u["hasPassword"]?.boolValue ?? false)
        }
    }

    /// Switch to another Home user. Returns that user's account token (use it with `servers(token:)`
    /// to get their server access tokens).
    public func switchUser(uuid: String, pin: String?, token: String) async throws -> String {
        var query: [(String, String)] = []
        if let pin, !pin.isEmpty { query.append(("pin", pin)) }
        let json: JSONValue
        do {
            json = try await request(.post, "/api/v2/home/users/\(uuid)/switch", query: query, token: token)
        } catch APIError.unauthorized, APIError.http(status: 403, _) {
            throw APIError.loginFailed("Wrong PIN.")
        }
        guard let t = json["authToken"]?.stringValue ?? json["authenticationToken"]?.stringValue, !t.isEmpty else {
            throw APIError.decoding("switch user: no authToken")
        }
        return t
    }

    // MARK: Transport

    static func pin(from j: JSONValue) throws -> PlexPin {
        guard let id = j["id"]?.intValue, let code = j["code"]?.stringValue else { throw APIError.decoding("pin: missing id/code") }
        let token = j["authToken"]?.stringValue
        return PlexPin(id: id, code: code, clientIdentifier: j["clientIdentifier"]?.stringValue,
                       expiresAt: j["expiresAt"]?.stringValue.flatMap(JSONCoding.parseDate),
                       authToken: token?.isEmpty == true ? nil : token)
    }

    private func request(_ method: HTTPMethod, _ path: String, query: [(String, String)] = [], token: String? = nil) async throws -> JSONValue {
        let url = try HTTPClient.build(base: plexTV, path: path, query: query)
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = method.rawValue
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in client.parameters { req.setValue(v, forHTTPHeaderField: k) }
        if let token, !token.isEmpty { req.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw APIError.network("plex.tv: \(e.localizedDescription)")
        }
        guard let http = resp as? HTTPURLResponse else { throw APIError.network("Invalid response") }
        switch http.statusCode {
        case 200..<300:
            if data.isEmpty { return .null }
            return try HTTPClient.decode(JSONValue.self, from: data, path: path)
        case 401: throw APIError.unauthorized("Plex")
        default: throw APIError.http(status: http.statusCode, message: HTTPClient.errorMessage(from: data))
        }
    }
}
