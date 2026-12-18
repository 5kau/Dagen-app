import SwiftUI

extension GoogleAPI {
    /// Merker en e-post som lest eller ulest (krever gmail.modify).
    static func setRead(_ id: String, _ read: Bool) async throws {
        let key = read ? "removeLabelIds" : "addLabelIds"
        _ = try await send("POST", "\(mailBase)/\(id)/modify", [key: ["UNREAD"]])
    }
    /// Arkiverer: fjerner fra innboksen, men sletter ikke.
    static func archive(_ id: String) async throws {
        _ = try await send("POST", "\(mailBase)/\(id)/modify", ["removeLabelIds": ["INBOX"]])
    }
    /// Angrer arkivering.
    static func unarchive(_ id: String) async throws {
        _ = try await send("POST", "\(mailBase)/\(id)/modify", ["addLabelIds": ["INBOX"]])
    }
}

extension HubMail: Hashable {
    static func == (a: HubMail, b: HubMail) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}
