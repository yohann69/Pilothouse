import SwiftUI
import PilothouseKit
import PilothouseUI

/// Jellyfin / Emby sign-in: pick a user, then password or Quick Connect. Only the access token and user id are kept.
struct JellyfinSignInSection: View {
    @Binding var config: ServiceConfig
    @State private var users: [MSUser] = []
    @State private var username = ""
    @State private var password = ""
    @State private var working = false
    @State private var quickCode: String?
    @State private var quickTask: Task<Void, Never>?
    @State private var error: String?
    @State private var signedInAs: String?

    private var hasURL: Bool { URL(string: config.url)?.host() != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !config.token.isEmpty {
                Label(signedInAs.map { "Signed in as \($0)" } ?? "Signed in", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            }
            if !users.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(users) { u in
                        Button { username = u.name } label: { Label(u.name, systemImage: u.isAdmin ? "person.badge.shield.checkmark" : "person") }
                            .buttonStyle(.glass).controlSize(.small)
                            .tint(username == u.name ? .accentColor : nil)
                    }
                }
            }
            HStack {
                TextField("", text: $username, prompt: Text("Username")).frame(maxWidth: 180)
                SecureField("", text: $password, prompt: Text("Password")).frame(maxWidth: 180).onSubmit(signIn)
                Button(config.token.isEmpty ? "Sign In" : "Sign In Again", action: signIn)
                    .buttonStyle(.glassProminent)
                    .disabled(!hasURL || username.isEmpty || working)
                if working && quickCode == nil { ProgressView().controlSize(.small) }
            }
            HStack {
                if let code = quickCode {
                    Text(code).font(.title2.monospaced().bold()).textSelection(.enabled)
                    Text("Enter this code under Quick Connect on a signed-in device.").font(.caption).foregroundStyle(.secondary)
                    Button("Cancel") { quickTask?.cancel() }.buttonStyle(.link)
                } else {
                    Button("Use Quick Connect", systemImage: "qrcode", action: quickConnect)
                        .disabled(!hasURL || working)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .task(id: config.url) {
            guard hasURL else { users = []; return }
            users = (try? await JellyfinAuth.publicUsers(config)) ?? []
        }
        .onDisappear { quickTask?.cancel() }
    }

    private func apply(_ c: JellyfinCredentials) {
        config.token = c.token
        config.userID = c.userID
        signedInAs = c.userName
        password = ""
        error = nil
    }

    private func signIn() {
        guard hasURL, !username.isEmpty else { return }
        working = true
        error = nil
        Task {
            do { apply(try await JellyfinAuth.authenticate(config, username: username, password: password)) }
            catch { self.error = error.localizedDescription }
            working = false
        }
    }

    private func quickConnect() {
        working = true
        error = nil
        let cfg = config
        quickTask = Task {
            defer { working = false; quickCode = nil; quickTask = nil }
            do {
                let creds = try await JellyfinAuth.quickConnect(cfg) { code in await MainActor.run { quickCode = code } }
                apply(creds)
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
    }
}
