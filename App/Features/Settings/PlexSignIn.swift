import SwiftUI
import AppKit
import PilothouseKit

/// "Sign in with Plex" (PIN flow, LIB-C1/C2): opens plex.tv in the browser, waits for approval, then fills the
/// connection with the chosen server's best local/remote addresses and its access token.
struct PlexSignInSection: View {
    @Binding var config: ServiceConfig
    @State private var task: Task<Void, Never>?
    @State private var servers: [PlexServer] = []
    @State private var accountToken = ""
    @State private var error: String?
    @State private var probing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button { signIn() } label: {
                    Label(config.token.isEmpty ? "Sign in with Plex" : "Sign In Again", systemImage: "person.badge.key")
                }
                .buttonStyle(.glassProminent)
                .disabled(task != nil)
                if task != nil {
                    ProgressView().controlSize(.small)
                    Text("Approve the code in your browser…").foregroundStyle(.secondary)
                    Button("Cancel") { task?.cancel() }.buttonStyle(.link)
                } else if !config.token.isEmpty {
                    Label("Signed in", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    if probing {
                        ProgressView().controlSize(.small)
                        Text("Finding the best address…").foregroundStyle(.secondary)
                    } else {
                        Button("Find Best Address", action: findBestAddress)
                            .help("Test every address the server advertises and keep one that answers")
                    }
                }
            }
            if servers.count > 1 {
                Picker("Server", selection: Binding(get: { config.userID }, set: { id in
                    if let s = servers.first(where: { $0.id == id }) { apply(s) }
                })) {
                    ForEach(servers) { s in Text(s.owned ? s.name : "\(s.name) (shared)").tag(s.id) }
                }
                .frame(maxWidth: 360)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .onDisappear { task?.cancel() }
    }

    private func signIn() {
        error = nil
        task = Task {
            defer { task = nil }
            do {
                let auth = PlexAuth()
                let pin = try await auth.createPin()
                NSWorkspace.shared.open(auth.authURL(for: pin))
                let token = try await auth.waitForToken(pin: pin)
                accountToken = token
                servers = try await auth.servers(token: token).sorted { ($0.owned ? 0 : 1, $0.name) < ($1.owned ? 0 : 1, $1.name) }
                guard let first = servers.first(where: { $0.id == config.userID }) ?? servers.first(where: \.presence) ?? servers.first else {
                    error = "No Plex Media Server is available to this account."
                    return
                }
                apply(first)
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func apply(_ server: PlexServer) {
        config.token = server.accessToken ?? accountToken
        config.userID = server.id
        if let urls = server.suggestedURLs {
            config.url = urls.primary
            config.fallbackURL = urls.fallback
        }
        if config.name.isEmpty || config.name.hasPrefix(ServiceKind.plex.displayName) { config.name = server.name }
        Task { await pickReachable(server) }
    }

    /// Replaces the preferred address with one that really answers from this Mac.
    private func pickReachable(_ server: PlexServer) async {
        probing = true
        defer { probing = false }
        if let urls = await server.reachableURLs(token: server.accessToken ?? accountToken) {
            config.url = urls.primary
            config.fallbackURL = urls.fallback
            error = nil
        } else {
            error = "None of \(server.name)'s addresses answered from this Mac. Check that it's on, or enter its address manually."
        }
    }

    /// Uses the saved token to look the server up again and pick a reachable address (no new sign-in).
    private func findBestAddress() {
        guard !config.token.isEmpty else { return }
        Task {
            probing = true
            do {
                let all = try await PlexAuth().servers(token: config.token)
                guard let server = all.first(where: { $0.id == config.userID }) ?? all.first(where: \.owned) ?? all.first else {
                    error = "This account can't see any Plex server."; probing = false; return
                }
                servers = all
                await pickReachable(server)
            } catch {
                self.error = error.localizedDescription
                probing = false
            }
        }
    }
}
