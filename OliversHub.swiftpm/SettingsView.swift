import SwiftUI
import AuthenticationServices

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var key = Keychain.get(ClaudeClient.keyName) ?? ""
    @AppStorage("faceid-lock") private var faceID = true
    @AppStorage("appearance") private var appearance = Appearance.system.rawValue
    @State private var footballKey = Keychain.get(Football.keyName) ?? ""
    @State private var bringUid = Keychain.get(BringAPI.uidName) ?? ""
    @State private var bringKey = Keychain.get(BringAPI.keyName) ?? ""
    @AppStorage("football-key-version") private var footballKeyVersion = 0
    @ObservedObject private var google = GoogleAuth.shared
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var googleError: String?
    @ObservedObject private var dropbox = DropboxAuth.shared
    @State private var dropboxError: String?
    @State private var manualCode = ""
    @ObservedObject private var spotify = SpotifyAuth.shared
    @State private var spotifyError: String?
    @State private var manualStarted = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("sk-ant-…", text: $key)
                } header: { Text("Claude-API-nøkkel") } footer: {
                    Text("Lagres bare i Keychain på telefonen. Lag en på console.anthropic.com.")
                }
                Section {
                    SecureField("Nøkkel fra football-data.org", text: $footballKey)
                } header: { Text("Fotball-nøkkel") } footer: {
                    Text("Gratis på football-data.org. Lagres bare i Keychain på telefonen.")
                }
                Section {
                    TextField("Mybring-brukernavn (e-post)", text: $bringUid)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
                    SecureField("API-nøkkel", text: $bringKey)
                } header: { Text("Posten/Bring-sporing") } footer: {
                    Text("Gratis: lag Mybring-konto på mybring.com, så Innstillinger → API. Lagres bare i Keychain på telefonen.")
                }
                MemorySection()
                Section("Sikkerhet") {
                    Toggle("Lås med Face ID", isOn: $faceID)
                }
                Section("Utseende") {
                    Picker("Modus", selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                }
                Section("Kontoer") {
                    if !GoogleConfig.isConfigured {
                        Label("Google: Client ID mangler i GoogleAuth.swift", systemImage: "calendar")
                    } else if google.signedIn {
                        Button("Logg ut av Google", role: .destructive) { google.signOut() }
                    } else {
                        Button { Task { await signIn() } } label: {
                            Label("Logg inn med Google", systemImage: "calendar")
                        }
                    }
                    if let googleError { Text(googleError).font(.caption).foregroundStyle(.red) }
                    if !SpotifyConfig.isConfigured {
                        Label("Spotify: Client ID mangler i Spotify.swift", systemImage: "music.note")
                    } else if spotify.signedIn {
                        Button("Logg ut av Spotify", role: .destructive) { spotify.signOut() }
                    } else {
                        Button { Task { await signInSpotify() } } label: {
                            Label("Logg inn med Spotify", systemImage: "music.note")
                        }
                    }
                    if let spotifyError { Text(spotifyError).font(.caption).foregroundStyle(.red) }
                    if !DropboxConfig.isConfigured {
                        Label("Dropbox: App key mangler i Dropbox.swift", systemImage: "shippingbox")
                    } else if dropbox.signedIn {
                        Button("Logg ut av Dropbox", role: .destructive) { dropbox.signOut() }
                    } else {
                        Button { Task { await signInDropbox() } } label: {
                            Label("Logg inn med Dropbox", systemImage: "shippingbox")
                        }
                    }
                    if DropboxConfig.isConfigured && !dropbox.signedIn {
                        Button {
                            UIPasteboard.general.url = dropbox.manualURL()
                            manualStarted = true
                        } label: { Label("Logg inn med kode via Mac", systemImage: "laptopcomputer.and.iphone") }
                        if manualStarted {
                            Text("Lenken er kopiert. Lim den inn i nettleseren på Macen (der du er logget inn på Dropbox), trykk Tillat, og lim koden inn her.")
                                .font(.caption).foregroundStyle(.secondary)
                            TextField("Kode fra Dropbox", text: $manualCode)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button("Fullfør innlogging") {
                                Task {
                                    do { try await dropbox.finish(code: manualCode); dropboxError = nil; manualStarted = false }
                                    catch { dropboxError = "Koden virket ikke. Kopier lenken på nytt og prøv igjen." }
                                }
                            }.disabled(manualCode.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    if let dropboxError { Text(dropboxError).font(.caption).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Innstillinger")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ferdig") { Keychain.set(key.trimmingCharacters(in: .whitespacesAndNewlines),
                                                     for: ClaudeClient.keyName)
                        Keychain.set(footballKey.trimmingCharacters(in: .whitespacesAndNewlines), for: Football.keyName)
                        footballKeyVersion += 1
                        Keychain.set(bringUid.trimmingCharacters(in: .whitespacesAndNewlines), for: BringAPI.uidName)
                        Keychain.set(bringKey.trimmingCharacters(in: .whitespacesAndNewlines), for: BringAPI.keyName)
                        dismiss() }
                }
            }
        }
    }

    func signIn() async {
        do {
            let cb = try await webAuth.authenticate(using: google.authURL(),
                                                    callbackURLScheme: GoogleConfig.scheme,
                                                    preferredBrowserSession: .ephemeral)
            try await google.finish(callback: cb)
            googleError = nil
        } catch {
            googleError = "Innloggingen ble ikke fullført."
        }
    }

    func signInDropbox() async {
        do {
            let cb = try await webAuth.authenticate(using: dropbox.authURL(),
                                                    callbackURLScheme: DropboxConfig.scheme,
                                                    preferredBrowserSession: .shared)
            try await dropbox.finish(callback: cb)
            dropboxError = nil
        } catch {
            dropboxError = "Innloggingen ble ikke fullført."
        }
    }

    func signInSpotify() async {
        do {
            let cb = try await webAuth.authenticate(using: spotify.authURL(),
                                                    callbackURLScheme: SpotifyConfig.scheme,
                                                    preferredBrowserSession: .shared)
            try await spotify.finish(callback: cb)
            spotifyError = nil
        } catch {
            spotifyError = "Innloggingen ble ikke fullført."
        }
    }
}
