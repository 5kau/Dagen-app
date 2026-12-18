import Foundation

/// Verktøyene assistenten kan bruke.
enum AssistantTools {
    static func str(_ i: [String: Any], _ k: String) -> String { i[k] as? String ?? "" }
    static func obj(_ props: [String: Any], _ req: [String]) -> [String: Any] {
        ["type": "object", "properties": props, "required": req]
    }
    static let txt: [String: Any] = ["type": "string"]
    static func s(_ d: String) -> [String: Any] { ["type": "string", "description": d] }

    static var all: [ClaudeClient.Tool] {
        [
            .init(name: "les_kalender",
                  description: "Henter avtaler fra Olivers Google-kalender i en periode. Gir id-er som trengs for å flytte.",
                  schema: obj(["fra": s("yyyy-MM-ddTHH:mm"), "til": s("yyyy-MM-ddTHH:mm")], ["fra", "til"])) {
                try await GoogleAPI.eventsText(from: str($0, "fra"), to: str($0, "til"))
            },
            .init(name: "opprett_avtale",
                  description: "Lager en ny avtale i kalenderen.",
                  schema: obj(["tittel": txt, "start": s("yyyy-MM-ddTHH:mm"), "slutt": s("yyyy-MM-ddTHH:mm"), "sted": txt],
                              ["tittel", "start", "slutt"]),
                  confirm: { "Opprette «\(str($0, "tittel"))» \(pretty(str($0, "start")))?" }) {
                try await GoogleAPI.createEvent(title: str($0, "tittel"), start: str($0, "start"),
                                                end: str($0, "slutt"), place: $0["sted"] as? String)
            },
            .init(name: "flytt_avtale",
                  description: "Flytter en eksisterende avtale (id fra les_kalender) til ny tid.",
                  schema: obj(["id": txt, "tittel": s("for visning"), "start": s("yyyy-MM-ddTHH:mm"), "slutt": s("yyyy-MM-ddTHH:mm")],
                              ["id", "start", "slutt"]),
                  confirm: { "Flytte «\(str($0, "tittel"))» til \(pretty(str($0, "start")))?" }) {
                try await GoogleAPI.moveEvent(id: str($0, "id"), start: str($0, "start"), end: str($0, "slutt"))
            },
            .init(name: "endre_avtale",
                  description: "Endrer en eksisterende avtale (id fra les_kalender): tittel, tid, sted og/eller notat. Send bare feltene som skal endres.",
                  schema: obj(["id": txt, "tittel": s("ny tittel"), "gammel_tittel": s("for visning"),
                               "start": s("yyyy-MM-ddTHH:mm"), "slutt": s("yyyy-MM-ddTHH:mm"),
                               "sted": txt, "notat": txt], ["id"]),
                  confirm: { i in
                      var parts: [String] = []
                      if let t = i["tittel"] as? String, !t.isEmpty { parts.append("tittel → «\(t)»") }
                      if let st = i["start"] as? String, !st.isEmpty { parts.append("tid → \(pretty(st))") }
                      if let p = i["sted"] as? String { parts.append("sted → \(p.isEmpty ? "(tomt)" : p)") }
                      if i["notat"] is String { parts.append("nytt notat") }
                      return "Endre «\(str(i, "gammel_tittel"))»: \(parts.joined(separator: ", "))?"
                  }) {
                try await GoogleAPI.updateEvent(id: str($0, "id"), title: $0["tittel"] as? String,
                                                start: $0["start"] as? String, end: $0["slutt"] as? String,
                                                place: $0["sted"] as? String, note: $0["notat"] as? String)
            },
            .init(name: "slett_avtale",
                  description: "Sletter en avtale fra kalenderen (id fra les_kalender).",
                  schema: obj(["id": txt, "tittel": s("for visning")], ["id"]),
                  confirm: { "Slette «\(str($0, "tittel"))» fra kalenderen? Dette kan ikke angres." }) {
                try await GoogleAPI.deleteEvent(id: str($0, "id"))
            },
            .init(name: "fargelegg_dager",
                  description: "Gir dager i kalenderen en farge (og valgfri etikett, f.eks. «Ferie»). Fargene vises bare i Dagen-appen. Farger: rød, oransje, gul, grønn, mint, blå, lilla, rosa, grå. Bruk farge «ingen» for å fjerne.",
                  schema: obj(["fra": s("yyyy-MM-dd"), "til": s("valgfri, yyyy-MM-dd (til og med)"),
                               "farge": s("rød, oransje, gul, grønn, mint, blå, lilla, rosa, grå eller ingen"),
                               "etikett": s("valgfri kort tekst")], ["fra", "farge"]),
                  confirm: { i in
                      let til = str(i, "til"), f = str(i, "farge"), e = str(i, "etikett")
                      let periode = til.isEmpty || til == str(i, "fra") ? prettyDay(str(i, "fra")) : "\(prettyDay(str(i, "fra"))) – \(prettyDay(til))"
                      if f.lowercased() == "ingen" { return "Fjerne fargen på \(periode)?" }
                      return "Fargelegge \(periode) \(f.lowercased())" + (e.isEmpty ? "?" : " med etiketten «\(e)»?")
                  }) { i in
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = .current
                guard let from = f.date(from: str(i, "fra")) else { return "Ugyldig dato: \(str(i, "fra"))" }
                let to = f.date(from: str(i, "til")) ?? from
                let days = DayColorStore.days(from: from, to: to)
                let farge = str(i, "farge")
                if farge.lowercased() == "ingen" {
                    await DayColorStore.shared.set(nil, for: days)
                    return "Fjernet fargen på \(days.count) dag(er)."
                }
                guard let key = DayColors.resolve(farge) else { return "Ukjent farge «\(farge)»." }
                let label = i["etikett"] as? String
                await DayColorStore.shared.set(key, label: label, for: days)
                return "Fargela \(days.count) dag(er) \(DayColors.name(key).lowercased())."
            },
            .init(name: "les_dagfarger",
                  description: "Viser hvilke dager som har farge/etikett i Dagen-kalenderen i en periode.",
                  schema: obj(["fra": s("yyyy-MM-dd"), "til": s("yyyy-MM-dd")], ["fra", "til"])) { i in
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = .current
                guard let from = f.date(from: str(i, "fra")), let to = f.date(from: str(i, "til")) else { return "Ugyldig dato." }
                return await DayColorStore.shared.text(from: from, to: to)
            },
            .init(name: "sok_epost",
                  description: "Søker i Gmail med Gmail-søkesyntaks (f.eks. 'is:unread', 'from:ola', 'faktura newer_than:7d').",
                  schema: obj(["sok": txt], ["sok"])) {
                try await GoogleAPI.searchMail(str($0, "sok"))
            },
            .init(name: "les_epost",
                  description: "Leser hele e-posten med gitt id (fra sok_epost).",
                  schema: obj(["id": txt], ["id"])) {
                try await GoogleAPI.readMail(id: str($0, "id"))
            },
            .init(name: "les_vedlegg",
                  description: "Åpner vedleggene i en e-post (id fra sok_epost) så du kan se dem: PDF, bilder og tekstfiler. Høyst 3 om gangen; oppgi filnavn for å velge ett.",
                  schema: obj(["id": txt, "filnavn": s("valgfri, del av filnavnet")], ["id"]),
                  run: { _ in "" },
                  runBlocks: { try await GoogleAPI.attachmentBlocks(messageId: str($0, "id"), filename: $0["filnavn"] as? String) }),
            .init(name: "les_onskeliste",
                  description: "Viser Olivers ønskeliste (navn, pris, butikk, lenke).",
                  schema: obj([:], [])) { _ in await WishStore.shared.summary },
            .init(name: "legg_paa_onskeliste",
                  description: "Legger en produktlenke på ønskelisten. Navn, bilde og pris hentes automatisk.",
                  schema: obj(["lenke": txt], ["lenke"]),
                  confirm: { "Legge \(str($0, "lenke")) på ønskelisten?" }) {
                await WishStore.shared.add(str($0, "lenke")) ?? "Lagt til på ønskelisten."
            },
            .init(name: "lag_utkast",
                  description: "Lagrer et e-postutkast i Gmail. Sender ALDRI. Bruk bare adresser fra e-poster du har lest eller som Oliver har skrevet.",
                  schema: obj(["til": txt, "emne": txt, "tekst": txt, "traad_id": s("valgfri, for svar")], ["til", "emne", "tekst"]),
                  confirm: { "Lagre utkast til \(str($0, "til")): «\(str($0, "emne"))»?" }) {
                try await GoogleAPI.createDraft(to: str($0, "til"), subject: str($0, "emne"),
                                                body: str($0, "tekst"), threadId: $0["traad_id"] as? String)
            },
            .init(name: "les_paaminnelser",
                  description: "Lister Olivers åpne påminnelser fra Påminnelser-appen.",
                  schema: obj([:], [])) { _ in
                try await Reminders.open()
            },
            .init(name: "lag_paaminnelse",
                  description: "Legger til en påminnelse/oppgave i Påminnelser-appen, med valgfri frist (varsler da).",
                  schema: obj(["tittel": txt, "frist": s("valgfri, yyyy-MM-ddTHH:mm"), "notat": txt], ["tittel"]),
                  confirm: {
                      let f = str($0, "frist")
                      return "Legge til påminnelse «\(str($0, "tittel"))»" + (f.isEmpty ? "?" : " \(pretty(f))?")
                  }) {
                try await Reminders.add(title: str($0, "tittel"), due: $0["frist"] as? String, note: $0["notat"] as? String)
            },
            .init(name: "spotify_lytting",
                  description: "Henter hva Oliver har hørt på i Spotify: sist spilt, mest spilt og toppartister siste 4 uker.",
                  schema: obj([:], [])) { _ in
                try await SpotifyAPI.summary()
            },
            .init(name: "vaer",
                  description: "Henter værvarselet for der Oliver er nå (yr/Meteorologisk institutt), resten av dagen.",
                  schema: obj([:], [])) { _ in
                await DayContext.shared.ensure()
                return await DayContext.shared.text
            },
            .init(name: "reisetid",
                  description: "Regner ut reisetid (bil, kollektivt, gange) fra der Oliver er nå til et sted, med Apple Kart. Gi ankomst for å få når han bør dra.",
                  schema: obj(["til": s("stedsnavn eller adresse"), "ankomst": s("valgfri, yyyy-MM-ddTHH:mm")], ["til"])) { i in
                guard let loc = await LocationService.current() else { return "Fant ikke posisjonen (har appen tilgang til stedstjenester?)." }
                let r = try await TravelAPI.eta(to: str(i, "til"), from: loc)
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
                return TravelAPI.text(r, arrive: f.date(from: str(i, "ankomst")))
            },
            .init(name: "bursdager",
                  description: "Lister bursdager fra Olivers kontakter de neste dagene (standard 60).",
                  schema: obj(["dager": ["type": "integer"]], [])) { i in
                await BirthdayStore.text(days: (i["dager"] as? Int) ?? 60)
            },
            .init(name: "husk",
                  description: "Lagrer et varig faktum om Oliver (person, adresse, vane, preferanse) i hukommelsen. Kort setning.",
                  schema: obj(["fakta": txt], ["fakta"])) {
                AssistantMemory.add(str($0, "fakta"))
            },
            .init(name: "glem",
                  description: "Sletter fra hukommelsen alt som inneholder teksten.",
                  schema: obj(["tekst": txt], ["tekst"])) {
                AssistantMemory.forget(str($0, "tekst"))
            },
            .init(name: "dropbox_sok",
                  description: "Søker etter filer og mapper i Olivers Dropbox etter navn eller innhold. Gir lenker.",
                  schema: obj(["sok": txt], ["sok"])) {
                try await DropboxAPI.search(str($0, "sok"))
            },
        ]
    }

    static func prettyDay(_ ymd: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: ymd) else { return ymd }
        return d.formatted(.dateTime.weekday(.wide).day().month().locale(Locale(identifier: "nb_NO")))
    }

    static func pretty(_ local: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        guard let d = f.date(from: local) else { return local }
        return d.formatted(.dateTime.weekday(.wide).day().month().hour().minute().locale(Locale(identifier: "nb_NO")))
    }

    static let statusText: [String: String] = [
        "les_kalender": "Ser i kalenderen …", "opprett_avtale": "Lager avtale …", "flytt_avtale": "Flytter avtale …", "endre_avtale": "Endrer avtale …", "slett_avtale": "Sletter avtale …",
        "sok_epost": "Søker i e-post …", "les_epost": "Leser e-post …", "les_vedlegg": "Åpner vedlegg …", "les_onskeliste": "Ser på ønskelisten …", "legg_paa_onskeliste": "Legger på ønskelisten …", "lag_utkast": "Lagrer utkast …",
        "les_paaminnelser": "Ser på påminnelser …", "lag_paaminnelse": "Lager påminnelse …", "dropbox_sok": "Søker i Dropbox …", "spotify_lytting": "Ser på musikken din …",
        "vaer": "Sjekker været …", "fargelegg_dager": "Fargelegger kalenderen …", "les_dagfarger": "Ser på fargene i kalenderen …", "bursdager": "Ser etter bursdager …", "husk": "Husker det …", "glem": "Glemmer …", "reisetid": "Regner ut reisetid …",
    ]
}
