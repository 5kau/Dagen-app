import Foundation
import CryptoKit

/// Spotify-innlogging med PKCE og Web API.
enum SpotifyConfig {
    /// Lim inn Client ID fra developer.spotify.com/dashboard.
    static let clientID = "db966ae75a9f422d8d205ff298f096e0"
    static let scheme = "olivershub-spotify"
    static let redirect = "olivershub-spotify://callback"
    static let scopes = "user-read-recently-played user-top-read user-read-currently-playing user-read-playback-state"
    static var isConfigured: Bool { !clientID.hasPrefix("LIM_INN") }
}

@MainActor
final class SpotifyAuth: ObservableObject {
    static let shared = SpotifyAuth()
    @Published private(set) var signedIn = Keychain.get("spotify-refresh") != nil
    private var accessToken: String?
    private var expires = Date.distantPast
    private var verifier = ""

    func authURL() -> URL {
        verifier = GoogleAuth.randomString()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            .init(name: "client_id", value: SpotifyConfig.clientID),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: SpotifyConfig.redirect),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "scope", value: SpotifyConfig.scopes),
        ]
        return c.url!
    }

    func finish(callback: URL) async throws {
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value else { throw URLError(.userCancelledAuthentication) }
        try await token(["grant_type": "authorization_code", "code": code, "redirect_uri": SpotifyConfig.redirect,
                         "client_id": SpotifyConfig.clientID, "code_verifier": verifier])
        signedIn = true
    }

    func signOut() {
        Keychain.set("", for: "spotify-refresh")
        accessToken = nil; signedIn = false
    }

    func validToken() async throws -> String {
        if let t = accessToken, expires > .now.addingTimeInterval(60) { return t }
        guard let r = Keychain.get("spotify-refresh") else { throw URLError(.userAuthenticationRequired) }
        try await token(["grant_type": "refresh_token", "refresh_token": r, "client_id": SpotifyConfig.clientID])
        return accessToken!
    }

    private func token(_ form: [String: String]) async throws {
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
        var c = URLComponents(); c.queryItems = form.map { .init(name: $0.key, value: $0.value) }
        req.httpBody = Data((c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let t = json["access_token"] as? String else {
            if json["error"] as? String == "invalid_grant" { signOut() }
            throw URLError(.userAuthenticationRequired)
        }
        accessToken = t
        expires = .now.addingTimeInterval(json["expires_in"] as? Double ?? 3000)
        if let r = json["refresh_token"] as? String { Keychain.set(r, for: "spotify-refresh") }
    }
}

enum SpotifyAPI {
    enum Tab: Int { case recent, topTracks, topArtists }

    static func get(_ path: String) async throws -> [String: Any] {
        let token = try await SpotifyAuth.shared.validToken()
        var req = URLRequest(url: URL(string: "https://api.spotify.com/v1/\(path)")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 204 { return [:] }   // ingenting spilles
        guard code == 200 else { throw URLError(.badServerResponse) }
        return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func image(_ images: Any?) -> URL? {
        let list = images as? [[String: Any]] ?? []
        // minste bilde som er minst 160 px, ellers det første
        let pick = list.filter { ($0["width"] as? Int ?? 0) >= 160 }.last ?? list.first
        return (pick?["url"] as? String).flatMap(URL.init)
    }

    static func track(_ t: [String: Any]) -> HubTrack {
        let artists = (t["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        return HubTrack(name: t["name"] as? String ?? "", artist: artists.joined(separator: ", "),
                        image: image((t["album"] as? [String: Any])?["images"]),
                        url: ((t["external_urls"] as? [String: Any])?["spotify"] as? String).flatMap(URL.init))
    }

    static func load(_ tab: Tab) async throws -> [HubTrack] {
        switch tab {
        case .recent:
            let j = try await get("me/player/recently-played?limit=20")
            return (j["items"] as? [[String: Any]] ?? []).compactMap { ($0["track"] as? [String: Any]).map(track) }
        case .topTracks:
            let j = try await get("me/top/tracks?time_range=short_term&limit=20")
            return (j["items"] as? [[String: Any]] ?? []).map(track)
        case .topArtists:
            let j = try await get("me/top/artists?time_range=short_term&limit=20")
            return (j["items"] as? [[String: Any]] ?? []).map { a in
                let genres = (a["genres"] as? [String] ?? []).prefix(2).joined(separator: ", ")
                return HubTrack(name: a["name"] as? String ?? "", artist: genres.isEmpty ? "Artist" : genres,
                                image: image(a["images"]),
                                url: ((a["external_urls"] as? [String: Any])?["spotify"] as? String).flatMap(URL.init))
            }
        }
    }

    static func nowPlaying() async throws -> (HubTrack, Bool)? {
        let j = try await get("me/player/currently-playing")
        guard let item = j["item"] as? [String: Any] else { return nil }
        return (track(item), j["is_playing"] as? Bool ?? false)
    }

    /// Tekstoppsummering for assistenten.
    static func summary() async throws -> String {
        async let r = load(.recent)
        async let t = load(.topTracks)
        async let a = load(.topArtists)
        let (recent, top, artists) = try await (r, t, a)
        func lines(_ x: [HubTrack]) -> String { x.prefix(10).map { "- \($0.name) – \($0.artist)" }.joined(separator: "\n") }
        return "Sist spilt:\n\(lines(recent))\n\nMest spilt siste 4 uker:\n\(lines(top))\n\nToppartister:\n\(lines(artists))"
    }
}
