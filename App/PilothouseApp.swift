import SwiftUI
import CoreSpotlight
import PilothouseKit
import PilothouseUI
import UniformTypeIdentifiers

@main
struct PilothouseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel.shared
    @AppStorage(Prefs.showMenuBar) private var showMenuBar = true

    init() {
        UserDefaults.standard.register(defaults: [
            Prefs.torrentInterval: 1.5,
            Prefs.backgroundInterval: 10.0,
            Prefs.posterSize: PosterSize.medium.rawValue,
            Prefs.notifyTorrentComplete: true,
            Prefs.showMenuBar: true,
            Prefs.menuBarShowsSpeed: true,
            Prefs.calendarDays: 30,
            Prefs.confirmDestructive: true,
            Prefs.showUnmonitoredCalendar: true,
            Prefs.tintedGlass: true
        ])
    }

    var body: some Scene {
        WindowGroup("Pilothouse", id: "main") {
            RootView()
                .openingNight()
                .environment(app)
                .frame(minWidth: 980, minHeight: 620)
                .onOpenURL { app.handle(url: $0) }
                .onContinueUserActivity(CSSearchableItemActionType) { SpotlightIndex.handle($0, app: app) }
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
        .windowToolbarStyle(.unified)
        .commands { AppCommands(app: app) }

        WindowGroup("Player", id: "player", for: PlaybackRequest.self) { $request in
            if let request {
                PlayerWindow(request: request)
                    .environment(app)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .windowResizability(.contentMinSize)
        // A player must never reopen (and start playing) by itself on the next launch.
        .restorationBehavior(.disabled)

        Settings {
            SettingsView()
                .environment(app)
        }

        MenuBarExtra(isInserted: $showMenuBar) {
            MenuBarView()
                .environment(app)
        } label: {
            MenuBarLabel()
                .environment(app)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { AppModel.shared.handle(url: url) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationHub.shared.start()
        WidgetPublisher.start()
        #if DEBUG
        DebugSelfTest.runIfRequested()
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct AppCommands: Commands {
    let app: AppModel
    @FocusedValue(\.refreshAction) private var refresh

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Add Torrent or Magnet…") {
                app.selection = .torrents
                app.showAddTorrent = true
            }
            .keyboardShortcut("o", modifiers: [.command])
            .disabled(!app.isConfigured(.qbittorrent))
        }
        CommandGroup(before: .toolbar) {
            Button("Go to Anything…") { app.showCommandPalette.toggle() }
                .keyboardShortcut("k", modifiers: .command)
            Divider()
        }
        CommandGroup(after: .toolbar) {
            Button("Refresh") { refresh?() }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(refresh == nil)
            Divider()
        }
        CommandGroup(after: .help) {
            Button("Replay Opening Animation") { NotificationCenter.default.post(name: .replayOpeningNight, object: nil) }
        }
        CommandMenu("Go") {
            Button(app.mode == .library ? "Switch to Manage" : "Switch to Library") { app.toggleMode() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Divider()
            ForEach(Section.sections(in: app.mode)) { section in
                if let key = section.shortcut {
                    Button(section.title) { app.selection = section }
                        .keyboardShortcut(key, modifiers: [.command])
                } else {
                    Button(section.title) { app.selection = section }
                }
            }
        }
        CommandMenu("Torrents") {
            Button("Resume All") { app.torrents?.perform("Resumed all") { try await $0.resume([]) } }
            Button("Pause All") { app.torrents?.perform("Paused all") { try await $0.pause([]) } }
            Divider()
            Button("Toggle Alternative Speed Limits") { app.torrents?.perform { try await $0.toggleAltSpeed() } }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Divider()
            Button("RSS Feeds & Rules…") { app.selection = .torrents; app.torrentTool = .rss }
                .disabled(!app.isConfigured(.qbittorrent))
            Button("Search Plugins…") { app.selection = .torrents; app.torrentTool = .search }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(!app.isConfigured(.qbittorrent))
            Button("Create Torrent…") { app.selection = .torrents; app.torrentTool = .creator }
                .disabled(!app.isConfigured(.qbittorrent))
            Divider()
            Button("qBittorrent Options…") {
                app.selection = .torrents
                app.showQBOptions = true
            }
            .keyboardShortcut(",", modifiers: [.command, .option])
            .disabled(!app.isConfigured(.qbittorrent))
        }
    }
}

// MARK: - Focused refresh action

struct RefreshActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var refreshAction: (() -> Void)? {
        get { self[RefreshActionKey.self] }
        set { self[RefreshActionKey.self] = newValue }
    }
}
