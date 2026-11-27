import SwiftUI
import AppIntents
import CoreSpotlight
import UniformTypeIdentifiers
import PilothouseKit

// MARK: - Spotlight

/// Puts every library title in macOS Spotlight; choosing one opens its page in Library mode.
@MainActor
enum SpotlightIndex {
    static let prefix = "pilothouse-title:"
    private static var lastSignature = 0

    static func update(_ app: AppModel) {
        let items = (CinemaCatalog.movies(app) + CinemaCatalog.shows(app)).filter(\.available)
        let signature = items.map(\.id).joined().hashValue
        guard !items.isEmpty, signature != lastSignature else { return }
        lastSignature = signature
        let searchable = items.map { i -> CSSearchableItem in
            let a = CSSearchableItemAttributeSet(contentType: i.kind == .movie ? .movie : .video)
            a.title = i.title
            a.displayName = i.title
            a.contentDescription = [i.metaLine, i.overview].compactMap { $0 }.joined(separator: "\n")
            a.keywords = i.genres + [i.kind == .movie ? "movie" : "tv show", "pilothouse"]
            if let y = i.year { a.contentCreationDate = Calendar.current.date(from: DateComponents(year: y)) }
            return CSSearchableItem(uniqueIdentifier: prefix + i.id, domainIdentifier: "io.github.yohann69.pilothouse.library", attributeSet: a)
        }
        let index = CSSearchableIndex.default()
        index.deleteSearchableItems(withDomainIdentifiers: ["io.github.yohann69.pilothouse.library"]) { _ in
            index.indexSearchableItems(searchable) { error in
                #if DEBUG
                UserDefaults.standard.set("\(searchable.count) items, error: \(error?.localizedDescription ?? "none")", forKey: "debug.spotlight.index")
                #endif
            }
        }
    }

    /// Opens the title a Spotlight result points to.
    static func handle(_ activity: NSUserActivity, app: AppModel) {
        guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String, id.hasPrefix(prefix) else { return }
        let key = String(id.dropFirst(prefix.count))
        guard let item = (CinemaCatalog.movies(app) + CinemaCatalog.shows(app)).first(where: { $0.id == key }) else { return }
        if app.mode != .library { app.toggleMode() }
        app.pendingCinemaItem = item
    }
}

// MARK: - App Intents (Shortcuts, Siri, Spotlight actions)

struct OpenTitleIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Title in Pilothouse"
    static let description = IntentDescription("Opens a movie or show from your library.")
    static let openAppWhenRun = true

    @Parameter(title: "Title") var name: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let app = AppModel.shared
        let q = name.lowercased()
        let all = CinemaCatalog.movies(app) + CinemaCatalog.shows(app)
        guard let item = all.first(where: { $0.title.lowercased() == q }) ?? all.first(where: { $0.title.lowercased().contains(q) }) else {
            return .result(dialog: "I couldn't find “\(name)” in your library.")
        }
        if app.mode != .library { app.toggleMode() }
        app.pendingCinemaItem = item
        return .result(dialog: "Opening \(item.title).")
    }
}

struct PauseAllDownloadsIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause All Downloads"
    static let description = IntentDescription("Pauses every torrent in qBittorrent.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let t = AppModel.shared.torrents else { return .result(dialog: "No qBittorrent connection is set up.") }
        try await t.client.pause([])
        return .result(dialog: "All downloads are paused.")
    }
}

struct ResumeAllDownloadsIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume All Downloads"
    static let description = IntentDescription("Resumes every torrent in qBittorrent.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let t = AppModel.shared.torrents else { return .result(dialog: "No qBittorrent connection is set up.") }
        try await t.client.resume([])
        return .result(dialog: "Downloads resumed.")
    }
}

struct DownloadSpeedIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Download Speed"
    static let description = IntentDescription("Tells you the current download and upload speed.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let t = AppModel.shared.torrents else { return .result(value: "", dialog: "No qBittorrent connection is set up.") }
        let s = t.server
        let text = "Downloading at \(Fmt.speed(s.dlSpeed)), uploading at \(Fmt.speed(s.upSpeed))."
        return .result(value: text, dialog: "\(text)")
    }
}

struct SwitchModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Pilothouse Mode"
    static let description = IntentDescription("Switches between Library and Manage.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.toggleMode()
        return .result()
    }
}

struct RunCleanupRulesIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Library Cleanup Rules"
    static let description = IntentDescription("Asks Maintainerr to evaluate its rules now.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let hub = MaintainerrHub.shared
        hub.configure(AppModel.shared.instances(.maintainerr).first)
        guard let c = hub.client else { return .result(dialog: "No Maintainerr connection is set up.") }
        try await c.runRules()
        return .result(dialog: "Maintainerr is running its rules.")
    }
}

struct PilothouseShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PauseAllDownloadsIntent(), phrases: ["Pause downloads in \(.applicationName)", "Pause all \(.applicationName) downloads"],
                    shortTitle: "Pause Downloads", systemImageName: "pause.circle")
        AppShortcut(intent: ResumeAllDownloadsIntent(), phrases: ["Resume downloads in \(.applicationName)"],
                    shortTitle: "Resume Downloads", systemImageName: "play.circle")
        AppShortcut(intent: DownloadSpeedIntent(), phrases: ["How fast is \(.applicationName) downloading"],
                    shortTitle: "Download Speed", systemImageName: "speedometer")
        AppShortcut(intent: SwitchModeIntent(), phrases: ["Switch \(.applicationName) mode"],
                    shortTitle: "Switch Mode", systemImageName: "rectangle.2.swap")
        AppShortcut(intent: RunCleanupRulesIntent(), phrases: ["Clean up my \(.applicationName) library"],
                    shortTitle: "Run Cleanup Rules", systemImageName: "hourglass")
    }
}
