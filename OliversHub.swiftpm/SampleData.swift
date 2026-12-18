import Foundation

struct HubEvent: Identifiable { let id = UUID(); let title: String; let start: Date; let place: String?; var allDay = false }
struct HubMail: Identifiable { let id = UUID(); let from: String; let subject: String; var unread: Bool; var gid: String = ""; var date: Date? = nil; var snippet: String = "" }
struct HubTrack: Identifiable { let id = UUID(); let name: String; let artist: String; var image: URL? = nil; var url: URL? = nil }
struct HubFolder: Identifiable { let id = UUID(); let name: String; let modified: Date; var path: String = "" }

/// Eksempeldata til innloggingene (Google, Spotify, Dropbox) er på plass.
enum Sample {
    static let events: [HubEvent] = [
        .init(title: "Eksempel: Møte", start: .now.addingTimeInterval(3600 * 3), place: "Oslo"),
        .init(title: "Eksempel: Trening", start: .now.addingTimeInterval(3600 * 26), place: nil),
    ]
    static let mail: [HubMail] = [
        .init(from: "Eksempel", subject: "Koble til Gmail i Innstillinger", unread: true),
    ]
    static let tracks: [HubTrack] = [
        .init(name: "Koble til Spotify", artist: "for å se det du har hørt på"),
    ]
    static let folders: [HubFolder] = [
        .init(name: "Koble til Dropbox", modified: .now),
    ]
}
