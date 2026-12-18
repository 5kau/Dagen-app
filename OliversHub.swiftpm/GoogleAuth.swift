import Foundation
import CryptoKit

/// Google-innlogging med PKCE (ingen hemmelig nøkkel trengs for iOS-klienter).
enum GoogleConfig {
    /// Lim inn Client ID fra Google Cloud (slutter på .apps.googleusercontent.com).
    static let clientID = "538739955463-cf064r0dtao7189jtrvlq8i7q3lik6o6.apps.googleusercontent.com"
    static let scopes = [
        "https://www.googleapis.com/auth/calendar.events",
        "https://www.googleapis.com/auth/gmail.modify",   // lese, merke som lest, arkivere (aldri slette eller sende)
        "https://www.googleapis.com/auth/gmail.compose",
    ]
    static var prefix: String { clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "") }
    static var scheme: String { "com.googleusercontent.apps.\(prefix)" }
    static var redirect: String { "\(scheme):/oauthredirect" }
    static var isConfigured: Bool { !clientID.hasPrefix("LIM_INN") }
}

@MainActor
final class GoogleAuth: ObservableObject {
    static let shared = GoogleAuth()
    @Published private(set) var signedIn = Keychain.get("google-refresh") != nil
    private var accessToken: String?
    private var expires = Date.distantPast
    private var verifier = ""

    /// Adressen innloggingssiden åpnes med.
    func authURL() -> URL {
        verifier = Self.randomString()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: GoogleConfig.clientID),
            .init(name: "redirect_uri", value: GoogleConfig.redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: GoogleConfig.scopes.joined(separator: " ")),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent"),
        ]
        return c.url!
    }

    /// Tar imot svaret fra innloggingssiden og bytter koden mot nøkler.
    func finish(callback: URL) async throws {
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value else { throw URLError(.userCancelledAuthentication) }
        try await token([
            "client_id": GoogleConfig.clientID, "code": code, "code_verifier": verifier,
            "grant_type": "authorization_code", "redirect_uri": GoogleConfig.redirect,
        ])
        signedIn = true
    }

    func signOut() {
        Keychain.set("", for: "google-refresh")
        accessToken = nil; signedIn = false
    }

    /// Gyldig tilgangsnøkkel, fornyes automatisk.
    func validToken() async throws -> String {
        if let t = accessToken, expires > .now.addingTimeInterval(60) { return t }
        guard let refresh = Keychain.get("google-refresh") else { throw URLError(.userAuthenticationRequired) }
        try await token(["client_id": GoogleConfig.clientID, "refresh_token": refresh, "grant_type": "refresh_token"])
        return accessToken!
    }

    private func token(_ form: [String: String]) async throws {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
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
        if let r = json["refresh_token"] as? String { Keychain.set(r, for: "google-refresh") }
    }

    static func randomString() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URL
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
