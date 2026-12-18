import Foundation
import CryptoKit

/// Dropbox-innlogging med PKCE og API-kall.
enum DropboxConfig {
    /// Lim inn App key fra dropbox.com/developers/apps.
    static let appKey = "mne0ygbju1khcxx"
    static var scheme: String { "db-\(appKey)" }
    static var redirect: String { "\(scheme)://2/token" }
    static var isConfigured: Bool { !appKey.hasPrefix("LIM_INN") }
}

@MainActor
final class DropboxAuth: ObservableObject {
    static let shared = DropboxAuth()
    @Published private(set) var signedIn = Keychain.get("dropbox-refresh") != nil
    private var accessToken: String?
    private var expires = Date.distantPast
    private var verifier = ""

    /// Uten redirect: Dropbox viser en kode som limes inn i appen (brukes fra en annen nettleser).
    func manualURL() -> URL {
        var c = URLComponents(url: authURL(), resolvingAgainstBaseURL: false)!
        c.queryItems = c.queryItems?.filter { $0.name != "redirect_uri" }
        return c.url!
    }

    func finish(code: String) async throws {
        try await token(["code": code.trimmingCharacters(in: .whitespacesAndNewlines),
                         "grant_type": "authorization_code", "code_verifier": verifier,
                         "client_id": DropboxConfig.appKey])
        signedIn = true
    }

    func authURL() -> URL {
        verifier = GoogleAuth.randomString()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(string: "https://www.dropbox.com/oauth2/authorize")!
        c.queryItems = [
            .init(name: "client_id", value: DropboxConfig.appKey),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: DropboxConfig.redirect),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "token_access_type", value: "offline"),
            // Ber bare om personlige tilganger, aldri team-tilganger (de krever jobbkonto).
            .init(name: "scope", value: "account_info.read files.metadata.read files.content.read files.content.write"),
        ]
        return c.url!
    }

    func finish(callback: URL) async throws {
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value else { throw URLError(.userCancelledAuthentication) }
        try await token(["code": code, "grant_type": "authorization_code", "code_verifier": verifier,
                         "client_id": DropboxConfig.appKey, "redirect_uri": DropboxConfig.redirect])
        signedIn = true
    }

    func signOut() {
        Keychain.set("", for: "dropbox-refresh")
        accessToken = nil; signedIn = false
    }

    func validToken() async throws -> String {
        if let t = accessToken, expires > .now.addingTimeInterval(60) { return t }
        guard let r = Keychain.get("dropbox-refresh") else { throw URLError(.userAuthenticationRequired) }
        try await token(["grant_type": "refresh_token", "refresh_token": r, "client_id": DropboxConfig.appKey])
        return accessToken!
    }

    private func token(_ form: [String: String]) async throws {
        var req = URLRequest(url: URL(string: "https://api.dropboxapi.com/oauth2/token")!)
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
        if let r = json["refresh_token"] as? String { Keychain.set(r, for: "dropbox-refresh") }
    }
}

struct DropboxEntry: Identifiable, Hashable {
    var id: String { path }
    let name: String, path: String, isFolder: Bool, modified: Date?
}

enum DropboxAPI {
    static let iso = ISO8601DateFormatter()

    static func post(_ endpoint: String, _ body: [String: Any]) async throws -> [String: Any] {
        let token = try await DropboxAuth.shared.validToken()
        var req = URLRequest(url: URL(string: "https://api.dropboxapi.com/2/\(endpoint)")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func entry(_ e: [String: Any]) -> DropboxEntry {
        DropboxEntry(name: e["name"] as? String ?? "", path: e["path_display"] as? String ?? "",
                     isFolder: e[".tag"] as? String == "folder",
                     modified: (e["server_modified"] as? String).flatMap { iso.date(from: $0) })
    }

    /// Mappene der filer er endret sist (ser gjennom inntil 10 000 filer).
    static func recentFolders(limit: Int = 8) async throws -> [HubFolder] {
        var page = try await post("files/list_folder", ["path": "", "recursive": true, "limit": 2000])
        var latest: [String: Date] = [:]
        for _ in 0..<5 {
            for e in (page["entries"] as? [[String: Any]] ?? []).map(entry) where !e.isFolder {
                guard let d = e.modified, let slash = e.path.lastIndex(of: "/") else { continue }
                let parent = slash == e.path.startIndex ? "/" : String(e.path[..<slash])
                if d > latest[parent, default: .distantPast] { latest[parent] = d }
            }
            guard page["has_more"] as? Bool == true, let cursor = page["cursor"] as? String else { break }
            page = try await post("files/list_folder/continue", ["cursor": cursor])
        }
        return latest.sorted { $0.value > $1.value }.prefix(limit).map { path, date in
            HubFolder(name: path == "/" ? "Dropbox" : String(path.split(separator: "/").last ?? ""),
                      modified: date, path: path)
        }
    }

    static func list(_ path: String) async throws -> [DropboxEntry] {
        let json = try await post("files/list_folder", ["path": path == "/" ? "" : path, "limit": 300])
        return (json["entries"] as? [[String: Any]] ?? []).map(entry)
            .sorted { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) }
    }

    static func search(_ query: String) async throws -> String {
        let json = try await post("files/search_v2", ["query": query, "options": ["max_results": 15]])
        let rows = (json["matches"] as? [[String: Any]] ?? []).compactMap { m -> String? in
            guard let md = ((m["metadata"] as? [String: Any])?["metadata"]) as? [String: Any] else { return nil }
            let e = entry(md)
            let when = e.modified.map { " (endret \($0.formatted(date: .abbreviated, time: .omitted)))" } ?? ""
            return "- \(e.isFolder ? "📁" : "📄") \(e.path)\(when) – \(webURL(e).absoluteString)"
        }
        return rows.isEmpty ? "Ingen treff i Dropbox." : rows.joined(separator: "\n")
    }

    static func webURL(_ e: DropboxEntry) -> URL {
        let p = e.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        return URL(string: "https://www.dropbox.com/\(e.isFolder ? "home" : "preview")\(p)")!
    }
}
