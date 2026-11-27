import Foundation
import UserNotifications
import PilothouseKit

/// Actionable macOS notifications: approve or decline new requests, keep titles that are about to be
/// cleaned up, open finished downloads in the Library. Watches in the background while the app runs.
@MainActor
final class NotificationHub: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationHub()

    enum Category: String { case request = "PH_REQUEST", leaving = "PH_LEAVING", download = "PH_DOWNLOAD" }
    enum Action: String { case approve = "PH_APPROVE", decline = "PH_DECLINE", keep = "PH_KEEP", open = "PH_OPEN" }

    static let notifyRequestsKey = "notify.requests"
    static let notifyLeavingKey = "notify.leaving"

    private var watcher: Task<Void, Never>?

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Category.request.rawValue, actions: [
                UNNotificationAction(identifier: Action.approve.rawValue, title: "Approve", options: []),
                UNNotificationAction(identifier: Action.decline.rawValue, title: "Decline", options: [.destructive]),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.leaving.rawValue, actions: [
                UNNotificationAction(identifier: Action.keep.rawValue, title: "Keep It", options: []),
                UNNotificationAction(identifier: Action.open.rawValue, title: "Open", options: [.foreground]),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.download.rawValue, actions: [
                UNNotificationAction(identifier: Action.open.rawValue, title: "Open in Library", options: [.foreground]),
            ], intentIdentifiers: []),
        ])
        if UserDefaults.standard.object(forKey: Self.notifyRequestsKey) == nil { UserDefaults.standard.set(true, forKey: Self.notifyRequestsKey) }
        if UserDefaults.standard.object(forKey: Self.notifyLeavingKey) == nil { UserDefaults.standard.set(true, forKey: Self.notifyLeavingKey) }
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        watcher?.cancel()
        watcher = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))       // let the stores load first
            while !Task.isCancelled {
                await self?.checkRequests()
                await self?.checkLeaving()
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    // MARK: Watchers

    /// New pending requests since the last check (remembered across launches, so nothing repeats).
    private func checkRequests() async {
        guard UserDefaults.standard.bool(forKey: Self.notifyRequestsKey), let seerr = AppModel.shared.seerr else { return }
        guard let page = try? await seerr.client.requests(filter: .pending, take: 20) else { return }
        let key = "notify.seenRequests"
        var seen = Set(UserDefaults.standard.array(forKey: key) as? [Int] ?? [])
        let firstRun = UserDefaults.standard.object(forKey: key) == nil
        for r in page.results where !seen.contains(r.id) {
            seen.insert(r.id)
            guard !firstRun else { continue }   // don't flood with the existing backlog on first launch
            let isMovie = r.type != "tv"
            let title = await titleFor(r, seerr: seerr) ?? (isMovie ? "A movie" : "A show")
            post(id: "request-\(r.id)", category: .request, title: "New request: \(title)",
                 body: "\(r.requestedBy?.name ?? "Someone") asked for \(isMovie ? "this movie" : "this show")" + ((r.is4k ?? false) ? " in 4K." : "."),
                 info: ["requestID": r.id])
        }
        UserDefaults.standard.set(Array(seen.suffix(500)), forKey: key)
    }

    private func titleFor(_ r: SeerrRequest, seerr: SeerrStore) async -> String? {
        guard let tmdb = r.media?.tmdbId else { return nil }
        return try? await seerr.client.details(tmdbId: tmdb, isMovie: r.type != "tv").displayTitle
    }

    /// Titles leaving within 3 days, each announced once.
    private func checkLeaving() async {
        guard UserDefaults.standard.bool(forKey: Self.notifyLeavingKey) else { return }
        let hub = MaintainerrHub.shared
        hub.configure(AppModel.shared.instances(.maintainerr).first)
        guard hub.client != nil else { return }
        await hub.load()
        let key = "notify.leavingAnnounced"
        var announced = Set(UserDefaults.standard.array(forKey: key) as? [Int] ?? [])
        var shownForTitle = Set<String>()
        for l in hub.leaving where (l.media.daysLeft ?? 99) <= 3 && !announced.contains(l.media.id) {
            announced.insert(l.media.id)
            guard shownForTitle.insert(l.media.title).inserted else { continue }   // one banner per show, not per episode
            post(id: "leaving-\(l.media.id)", category: .leaving, title: "\(l.media.title) is leaving soon",
                 body: "\(l.media.countdown). Keep it to protect it from “\(l.collection.title)”.",
                 info: ["mediaID": l.media.id, "collectionID": l.collection.id, "tmdb": l.media.tmdbID ?? 0, "tvdb": l.media.tvdbID ?? 0])
        }
        UserDefaults.standard.set(Array(announced.suffix(2000)), forKey: key)
    }

    /// Called by the torrent store when a download finishes.
    func downloadFinished(_ name: String) {
        let match = Self.libraryMatch(forRelease: name)
        post(id: "download-\(name.hashValue)", category: .download,
             title: match.map { "\($0.title) is ready" } ?? "Download complete",
             body: match.map { _ in name } ?? name,
             info: ["itemID": match?.id ?? ""])
    }

    /// Best-effort: which library title a release name belongs to ("Black.Crab.2022.2160p…" → Black Crab).
    static func libraryMatch(forRelease name: String) -> CinemaItem? {
        let app = AppModel.shared
        let norm = name.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
        return (CinemaCatalog.movies(app) + CinemaCatalog.shows(app))
            .filter { i in
                let t = i.title.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
                return t.count > 2 && norm.hasPrefix(t + " ")
            }
            .max { $0.title.count < $1.title.count }
    }

    private func post(id: String, category: Category, title: String, body: String, info: [String: Any]) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.categoryIdentifier = category.rawValue
        c.userInfo = info
        c.threadIdentifier = category.rawValue
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    // MARK: Delegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .sound, .list] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        let category = response.notification.request.content.categoryIdentifier
        let requestID = info["requestID"] as? Int, mediaID = info["mediaID"] as? Int, itemID = info["itemID"] as? String
        let tmdb = info["tmdb"] as? Int, tvdb = info["tvdb"] as? Int
        await MainActor.run {
            let app = AppModel.shared
            switch (category, action) {
            case (Category.request.rawValue, Action.approve.rawValue):
                if let id = requestID { app.run("Request approved") { try await app.seerr?.client.approve(requestId: id) } }
            case (Category.request.rawValue, Action.decline.rawValue):
                if let id = requestID { app.run("Request declined") { try await app.seerr?.client.decline(requestId: id) } }
            case (Category.request.rawValue, _):
                if app.mode != .manage { app.toggleMode() }
                app.selection = .requests
            case (Category.leaving.rawValue, Action.keep.rawValue):
                let hub = MaintainerrHub.shared
                if let l = hub.leaving.first(where: { $0.media.id == mediaID }) { hub.keep(l, app: app) }
            case (Category.leaving.rawValue, _):
                let item = (CinemaCatalog.movies(app) + CinemaCatalog.shows(app))
                    .first { ($0.tmdbID != nil && $0.tmdbID == tmdb) || ($0.tvdbID != nil && $0.tvdbID == tvdb) }
                if let item { if app.mode != .library { app.toggleMode() }; app.pendingCinemaItem = item }
            case (Category.download.rawValue, _):
                if let id = itemID, !id.isEmpty, let item = (CinemaCatalog.movies(app) + CinemaCatalog.shows(app)).first(where: { $0.id == id }) {
                    if app.mode != .library { app.toggleMode() }
                    app.pendingCinemaItem = item
                } else {
                    if app.mode != .manage { app.toggleMode() }
                    app.selection = .torrents
                }
            default: break
            }
        }
    }
}
