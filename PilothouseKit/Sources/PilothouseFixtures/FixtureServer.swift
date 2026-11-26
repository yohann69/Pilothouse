#if canImport(Network)
import Foundation
import Network

/// A tiny HTTP/1.1 server (keep-alive, Content-Length bodies) that hands every request to a `FixtureEngine`.
/// Binds to the loopback interface only.
public final class FixtureServer: @unchecked Sendable {
    public let engine: FixtureEngine
    private let listener: NWListener
    private let queue: DispatchQueue
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    /// - Parameter port: 0 picks a free port; read `port` after `start()`.
    public init(engine: FixtureEngine, port: UInt16 = 0) throws {
        self.engine = engine
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        listener = try NWListener(using: params)
        queue = DispatchQueue(label: "pilothouse.fixtures.\(engine.kind.rawValue)")
    }

    /// The bound port (valid once `start()` returned).
    public var port: UInt16 { listener.port?.rawValue ?? 0 }

    public var baseURL: String { "http://127.0.0.1:\(port)" }

    /// Starts listening and waits until the socket is bound.
    public func start() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { cont.resume() }
                case .failed(let e): once.run { cont.resume(throwing: e) }
                case .cancelled: once.run { cont.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        listener.cancel()
        queue.async { [self] in
            for c in connections.values { c.cancel() }
            connections.removeAll()
        }
    }

    private func accept(_ c: NWConnection) {
        connections[ObjectIdentifier(c)] = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c else { return }
            switch state {
            case .failed, .cancelled: self.connections[ObjectIdentifier(c)] = nil
            default: break
            }
        }
        c.start(queue: queue)
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if error != nil { c.cancel(); return }
            switch HTTPParser.parse(&buf) {
            case .incomplete:
                if complete { c.cancel() } else { self.receive(c, buffer: buf) }
            case .invalid:
                self.send(c, FixtureResponse.text("Bad Request", status: 400), keepAlive: false, then: buf)
            case .request(let req, let keepAlive):
                let resp = self.engine.respond(req)
                let rest = buf
                let deliver: @Sendable () -> Void = { [self] in
                    switch resp.action {
                    case .respond: self.send(c, resp, keepAlive: keepAlive, then: rest, headOnly: req.method == "HEAD")
                    case .reset: c.cancel()
                    case .timeout:
                        // Hold the connection open without answering; the client gives up on its own.
                        self.queue.asyncAfter(deadline: .now() + 300) { c.cancel() }
                    }
                }
                if resp.delayMs > 0 { self.queue.asyncAfter(deadline: .now() + .milliseconds(resp.delayMs), execute: deliver) }
                else { deliver() }
            }
        }
    }

    private func send(_ c: NWConnection, _ r: FixtureResponse, keepAlive: Bool, then rest: Data, headOnly: Bool = false) {
        var head = "HTTP/1.1 \(r.status) \(HTTPParser.reason(r.status))\r\n"
        for (k, v) in r.headers { head += "\(k): \(v)\r\n" }
        head += "Content-Length: \(r.body.count)\r\n"
        head += keepAlive ? "Connection: keep-alive\r\n\r\n" : "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        if !headOnly { out.append(r.body) }
        c.send(content: out, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil || !keepAlive { c.cancel(); return }
            self.receive(c, buffer: rest)
        })
    }
}

/// Runs a closure at most once (continuations must not resume twice).
private final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func run(_ f: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return }
        done = true
        f()
    }
}

/// Serves every service of a dataset on its manifest port (or on free ports when `randomPorts`).
public final class FixtureCluster: @unchecked Sendable {
    public private(set) var servers: [FixtureKind: FixtureServer] = [:]
    public let dataset: FixtureDataset

    public init(dataset: FixtureDataset) { self.dataset = dataset }

    /// - Parameters:
    ///   - randomPorts: bind every service to a free port (tests).
    ///   - basePort: when set, services bind to `basePort + kind.portOffset` instead of their manifest port.
    public func start(randomPorts: Bool = false, only: Set<FixtureKind>? = nil, basePort: UInt16? = nil) async throws {
        for (entry, engine) in dataset.services where only?.contains(entry.kind) ?? true {
            let port = randomPorts ? 0 : basePort.map { $0 + entry.kind.portOffset } ?? entry.port ?? entry.kind.defaultPort
            let s = try FixtureServer(engine: engine, port: port)
            try await s.start()
            servers[entry.kind] = s
        }
    }

    public func stop() { servers.values.forEach { $0.stop() } }

    public func url(_ kind: FixtureKind) -> String? { servers[kind]?.baseURL }
}
#endif

import Foundation

/// Minimal HTTP/1.1 request parser shared by the server (and testable on any platform).
public enum HTTPParser {
    public enum Result { case incomplete, invalid, request(FixtureRequest, keepAlive: Bool) }

    /// Consumes one complete request from the front of `buffer`.
    public static func parse(_ buffer: inout Data) -> Result {
        let sep = Data("\r\n\r\n".utf8)
        guard let range = buffer.range(of: sep) else { return buffer.count > 64 * 1024 ? .invalid : .incomplete }
        let headText = String(decoding: buffer[buffer.startIndex..<range.lowerBound], as: UTF8.self)
        var lines = headText.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = range.upperBound
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { return .incomplete }
        let bodyEnd = buffer.index(bodyStart, offsetBy: length)
        let body = Data(buffer[bodyStart..<bodyEnd])
        buffer = Data(buffer[bodyEnd...])
        var target = String(requestLine[1])
        if let schemeEnd = target.range(of: "://"), let slash = target[schemeEnd.upperBound...].firstIndex(of: "/") {
            target = String(target[slash...]) // absolute-form
        }
        let version = requestLine.count > 2 ? String(requestLine[2]) : "HTTP/1.1"
        let connection = headers["connection"]?.lowercased() ?? ""
        let keepAlive = version == "HTTP/1.0" ? connection == "keep-alive" : connection != "close"
        return .request(FixtureRequest(method: String(requestLine[0]), target: target, headers: headers, body: body), keepAlive: keepAlive)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 201: "Created"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 500: "Internal Server Error"
        case 502: "Bad Gateway"
        case 503: "Service Unavailable"
        default: "Status"
        }
    }
}
