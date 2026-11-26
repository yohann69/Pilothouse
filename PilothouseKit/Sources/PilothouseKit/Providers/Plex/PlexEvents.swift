import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Plex real-time notifications over `ws(s)://server/:/websockets/notifications`.
enum PlexEventStream {
    /// Reconnect delay after `attempt` consecutive failures: 1, 2, 4, 8, 16, 30, 30… seconds.
    static func backoff(attempt: Int) -> Duration {
        .seconds(min(30, 1 << min(max(attempt - 1, 0), 5)))
    }

    static func make(provider: PlexProvider) -> AsyncStream<MSEvent> {
        AsyncStream(bufferingPolicy: .bufferingNewest(256)) { continuation in
            let task = Task {
                var failures = 0
                while !Task.isCancelled {
                    guard let url = provider.notificationsURL() else { break }
                    var req = URLRequest(url: url)
                    for (k, v) in provider.client.headers { req.setValue(v, forHTTPHeaderField: k) }
                    if !provider.token.isEmpty { req.setValue(provider.token, forHTTPHeaderField: "X-Plex-Token") }
                    for h in provider.config.customHeaders where !h.name.isEmpty { req.setValue(h.value, forHTTPHeaderField: h.name) }
                    let socket = provider.webSocketSession.webSocketTask(with: req)
                    socket.resume()
                    do {
                        while !Task.isCancelled {
                            let message = try await withTaskCancellationHandler {
                                try await socket.receive()
                            } onCancel: {
                                socket.cancel(with: .goingAway, reason: nil)
                            }
                            failures = 0
                            let data: Data
                            switch message {
                            case .string(let s): data = Data(s.utf8)
                            case .data(let d): data = d
                            @unknown default: continue
                            }
                            guard let json = try? JSONCoding.decoder.decode(JSONValue.self, from: data) else { continue }
                            for event in PlexMapping.events(json) { continuation.yield(event) }
                        }
                    } catch {
                        // Dropped or refused: fall through to reconnect.
                    }
                    socket.cancel(with: .goingAway, reason: nil)
                    if Task.isCancelled { break }
                    failures += 1
                    try? await Task.sleep(for: backoff(attempt: failures))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
