import Foundation

/// Henter kalender og innboks direkte fra Google.
enum GoogleAPI {
    static func get(_ url: String) async throws -> [String: Any] {
        let token = try await GoogleAuth.shared.validToken()
        var req = URLRequest(url: URL(string: url)!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func events(days: Int = 30) async throws -> [HubEvent] {
        try await events(from: .now, to: .now.addingTimeInterval(Double(days) * 86400))
    }

    static func events(from: Date, to: Date) async throws -> [HubEvent] {
        let iso = ISO8601DateFormatter()
        var c = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
        c.queryItems = [.init(name: "timeMin", value: iso.string(from: from)), .init(name: "timeMax", value: iso.string(from: to)),
                        .init(name: "singleEvents", value: "true"), .init(name: "orderBy", value: "startTime"),
                        .init(name: "maxResults", value: "250")]
        let json = try await get(c.url!.absoluteString)
        let dayOnly = DateFormatter(); dayOnly.dateFormat = "yyyy-MM-dd"
        let isoFrac = ISO8601DateFormatter(); isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (json["items"] as? [[String: Any]] ?? []).compactMap { e in
            let s = e["start"] as? [String: Any] ?? [:]
            let date = (s["dateTime"] as? String).flatMap { iso.date(from: $0) ?? isoFrac.date(from: $0) }
                ?? (s["date"] as? String).flatMap { dayOnly.date(from: $0) }
            guard let date else { return nil }
            return HubEvent(title: e["summary"] as? String ?? "(uten tittel)", start: date,
                            place: e["location"] as? String, allDay: s["dateTime"] == nil)
        }
    }

    static func inbox(count: Int = 5) async throws -> [HubMail] {
        try await inboxPage(count: count, pageToken: nil).0
    }

    /// En side med innboks-e-post. Gir også token for neste side.
    static func inboxPage(count: Int, pageToken: String?) async throws -> ([HubMail], String?) {
        let base = "https://gmail.googleapis.com/gmail/v1/users/me/messages"
        var url = "\(base)?q=in%3Ainbox&maxResults=\(count)"
        if let pageToken { url += "&pageToken=\(pageToken)" }
        let list = try await get(url)
        let ids = (list["messages"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        let mails = try await withThrowingTaskGroup(of: (Int, HubMail).self) { group in
            for (i, id) in ids.enumerated() {
                group.addTask {
                    let m = try await get("\(base)/\(id)?format=metadata&metadataHeaders=From&metadataHeaders=Subject")
                    let headers = (m["payload"] as? [String: Any])?["headers"] as? [[String: Any]] ?? []
                    func h(_ n: String) -> String { headers.first { $0["name"] as? String == n }?["value"] as? String ?? "" }
                    var from = h("From")
                    if let lt = from.firstIndex(of: "<"), lt > from.startIndex {
                        from = String(from[..<lt]).trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\"")))
                    }
                    let unread = (m["labelIds"] as? [String] ?? []).contains("UNREAD")
                    let ms = Double(m["internalDate"] as? String ?? "") ?? 0
                    return (i, HubMail(from: from, subject: h("Subject"), unread: unread,
                                       gid: id, date: ms > 0 ? Date(timeIntervalSince1970: ms / 1000) : nil,
                                       snippet: m["snippet"] as? String ?? ""))
                }
            }
            var out: [(Int, HubMail)] = []
            for try await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return (mails, list["nextPageToken"] as? String)
    }
}

@MainActor
final class HubStore: ObservableObject {
    @Published var events: [HubEvent] = Sample.events
    @Published var mail: [HubMail] = Sample.mail
    @Published var googleError: String?
    @Published var folders: [HubFolder] = []

    func refresh() async {
        async let d: Void = refreshDropbox()
        await refreshGoogle()
        await d
    }

    func refreshDropbox() async {
        guard DropboxAuth.shared.signedIn else { folders = []; return }
        if let f = try? await DropboxAPI.recentFolders() { folders = f }
    }

    func refreshGoogle() async {
        guard GoogleAuth.shared.signedIn else { events = Sample.events; mail = Sample.mail; return }
        do {
            async let e = GoogleAPI.events()
            async let m = GoogleAPI.inbox()
            (events, mail) = try await (e, m)
            await DailyBrief.scheduleNotifications(events: events)
            googleError = nil
        } catch {
            googleError = "Kunne ikke hente fra Google. Logg inn på nytt under ⚙︎."
        }
    }
}

// MARK: - Skriving og søk (brukes av assistenten)
extension GoogleAPI {
    static func send(_ method: String, _ url: String, _ body: [String: Any]) async throws -> [String: Any] {
        let token = try await GoogleAuth.shared.validToken()
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static let calBase = "https://www.googleapis.com/calendar/v3/calendars/primary/events"

    /// "2026-12-14T14:00" -> Google-format med tidssone
    static func gtime(_ local: String) -> [String: Any] {
        let s = local.count == 16 ? local + ":00" : local
        return ["dateTime": s, "timeZone": TimeZone.current.identifier]
    }

    static func eventsText(from: String, to: String) async throws -> String {
        var c = URLComponents(string: calBase)!
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let iso = ISO8601DateFormatter()
        let a = f.date(from: from).map(iso.string) ?? iso.string(from: .now)
        let b = f.date(from: to).map(iso.string) ?? iso.string(from: .now.addingTimeInterval(7 * 86400))
        c.queryItems = [.init(name: "timeMin", value: a), .init(name: "timeMax", value: b),
                        .init(name: "singleEvents", value: "true"), .init(name: "orderBy", value: "startTime"),
                        .init(name: "maxResults", value: "50")]
        let json = try await get(c.url!.absoluteString)
        let items = (json["items"] as? [[String: Any]] ?? []).map { e -> [String: Any] in
            ["id": e["id"] ?? "", "tittel": e["summary"] ?? "", "start": e["start"] ?? [:],
             "slutt": e["end"] ?? [:], "sted": e["location"] ?? ""]
        }
        return items.isEmpty ? "Ingen avtaler i perioden." : jsonText(items)
    }

    static func createEvent(title: String, start: String, end: String, place: String?) async throws -> String {
        var body: [String: Any] = ["summary": title, "start": gtime(start), "end": gtime(end)]
        if let place, !place.isEmpty { body["location"] = place }
        let r = try await send("POST", calBase, body)
        return "Opprettet: \(r["htmlLink"] as? String ?? "ok")"
    }

    static func moveEvent(id: String, start: String, end: String) async throws -> String {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        _ = try await send("PATCH", "\(calBase)/\(safe)", ["start": gtime(start), "end": gtime(end)])
        return "Flyttet."
    }

    /// Endrer felter på en avtale. Bare feltene som er gitt, endres.
    static func updateEvent(id: String, title: String?, start: String?, end: String?,
                            place: String?, note: String?) async throws -> String {
        var body: [String: Any] = [:]
        if let title, !title.isEmpty { body["summary"] = title }
        if let start, !start.isEmpty { body["start"] = gtime(start) }
        if let end, !end.isEmpty { body["end"] = gtime(end) }
        if let place { body["location"] = place }
        if let note { body["description"] = note }
        guard !body.isEmpty else { return "Ingenting å endre." }
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        _ = try await send("PATCH", "\(calBase)/\(safe)", body)
        return "Avtalen er endret."
    }

    static func deleteEvent(id: String) async throws -> String {
        let token = try await GoogleAuth.shared.validToken()
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        var req = URLRequest(url: URL(string: "\(calBase)/\(safe)")!)
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) || http.statusCode == 410 else {
            throw URLError(.badServerResponse)
        }
        return "Avtalen er slettet."
    }

    static let mailBase = "https://gmail.googleapis.com/gmail/v1/users/me/messages"

    static func searchMail(_ query: String) async throws -> String {
        var c = URLComponents(string: mailBase)!
        c.queryItems = [.init(name: "q", value: query), .init(name: "maxResults", value: "10")]
        let list = try await get(c.url!.absoluteString)
        var out: [[String: Any]] = []
        for m in (list["messages"] as? [[String: Any]] ?? []) {
            guard let id = m["id"] as? String else { continue }
            let d = try await get("\(mailBase)/\(id)?format=metadata&metadataHeaders=From&metadataHeaders=Subject&metadataHeaders=Date")
            let headers = (d["payload"] as? [String: Any])?["headers"] as? [[String: Any]] ?? []
            var row: [String: Any] = ["id": id, "utdrag": d["snippet"] ?? ""]
            for h in headers { if let n = h["name"] as? String { row[n] = h["value"] ?? "" } }
            out.append(row)
        }
        return out.isEmpty ? "Ingen treff." : jsonText(out)
    }

    static func readMail(id: String) async throws -> String {
        let d = try await get("\(mailBase)/\(id)?format=full")
        let payload = d["payload"] as? [String: Any] ?? [:]
        let headers = payload["headers"] as? [[String: Any]] ?? []
        func h(_ n: String) -> String { headers.first { $0["name"] as? String == n }?["value"] as? String ?? "" }
        var body = ""
        func walk(_ p: [String: Any]) {
            if body.isEmpty, p["mimeType"] as? String == "text/plain",
               let raw = (p["body"] as? [String: Any])?["data"] as? String,
               let data = Data(base64URL: raw) { body = String(decoding: data, as: UTF8.self) }
            (p["parts"] as? [[String: Any]] ?? []).forEach(walk)
        }
        walk(payload)
        if body.isEmpty { body = d["snippet"] as? String ?? "" }
        return "Fra: \(h("From"))\nTil: \(h("To"))\nEmne: \(h("Subject"))\nDato: \(h("Date"))\nMessage-ID: \(h("Message-ID"))\nTråd: \(d["threadId"] ?? "")\n\n\(body.prefix(4000))" + attachmentList(attachments(in: payload))
    }

    static func createDraft(to: String, subject: String, body: String, threadId: String?,
                            inReplyTo: String? = nil) async throws -> String {
        let subj = "=?UTF-8?B?\(Data(subject.utf8).base64EncodedString())?="
        let reply = (inReplyTo?.isEmpty == false) ? "In-Reply-To: \(inReplyTo!)\r\nReferences: \(inReplyTo!)\r\n" : ""
        let mime = "To: \(to)\r\nSubject: \(subj)\r\n\(reply)MIME-Version: 1.0\r\nContent-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n\(Data(body.utf8).base64EncodedString(options: .lineLength76Characters))"
        var msg: [String: Any] = ["raw": Data(mime.utf8).base64URL]
        if let threadId, !threadId.isEmpty { msg["threadId"] = threadId }
        _ = try await send("POST", "https://gmail.googleapis.com/gmail/v1/users/me/drafts", ["message": msg])
        return "Utkast lagret i Gmail (ikke sendt)."
    }

    struct MailDetail {
        let id, threadId, from, fromEmail, to, subject, messageID, body: String
        let date: Date?
    }

    /// Hele e-posten, strukturert (for lesevisning i appen).
    static func mailDetail(id: String) async throws -> MailDetail {
        let d = try await get("\(mailBase)/\(id)?format=full")
        let payload = d["payload"] as? [String: Any] ?? [:]
        let headers = payload["headers"] as? [[String: Any]] ?? []
        func h(_ n: String) -> String {
            headers.first { ($0["name"] as? String)?.lowercased() == n.lowercased() }?["value"] as? String ?? ""
        }
        var plain = "", html = ""
        func walk(_ p: [String: Any]) {
            let mime = p["mimeType"] as? String ?? ""
            if let raw = (p["body"] as? [String: Any])?["data"] as? String, let data = Data(base64URL: raw) {
                let text = String(decoding: data, as: UTF8.self)
                if mime == "text/plain" && plain.isEmpty { plain = text }
                if mime == "text/html" && html.isEmpty { html = text }
            }
            (p["parts"] as? [[String: Any]] ?? []).forEach(walk)
        }
        walk(payload)
        var body = plain.isEmpty ? stripHTML(html) : plain
        if body.isEmpty { body = d["snippet"] as? String ?? "" }
        let from = h("From")
        var email = from, name = from
        if let lt = from.lastIndex(of: "<"), let gt = from.lastIndex(of: ">"), lt < gt {
            email = String(from[from.index(after: lt)..<gt])
            name = String(from[..<lt]).trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\"")))
            if name.isEmpty { name = email }
        }
        let ms = Double(d["internalDate"] as? String ?? "") ?? 0
        // marker som lest
        _ = try? await send("POST", "\(mailBase)/\(id)/modify", ["removeLabelIds": ["UNREAD"]])
        return MailDetail(id: id, threadId: d["threadId"] as? String ?? "", from: name, fromEmail: email,
                          to: h("To"), subject: h("Subject"), messageID: h("Message-ID"),
                          body: body.trimmingCharacters(in: .whitespacesAndNewlines),
                          date: ms > 0 ? Date(timeIntervalSince1970: ms / 1000) : nil)
    }

    static func stripHTML(_ html: String) -> String {
        var s = html
        for (pat, rep) in [("(?is)<(script|style)[^>]*>.*?</\\1>", ""), ("(?i)<br\\s*/?>", "\n"),
                           ("(?i)</(p|div|tr|h[1-6]|li)>", "\n"), ("<[^>]+>", ""), ("[ \\t]+", " "), ("\n\\s*\n\\s*\n+", "\n\n")] {
            s = s.replacingOccurrences(of: pat, with: rep, options: .regularExpression)
        }
        for (e, c) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
                       ("&aelig;", "æ"), ("&oslash;", "ø"), ("&aring;", "å"), ("&AElig;", "Æ"), ("&Oslash;", "Ø"), ("&Aring;", "Å")] {
            s = s.replacingOccurrences(of: e, with: c)
        }
        return s
    }

    static func jsonText(_ v: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "\(v)"
    }
}

extension Data {
    init?(base64URL s: String) {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        self.init(base64Encoded: b)
    }
}
