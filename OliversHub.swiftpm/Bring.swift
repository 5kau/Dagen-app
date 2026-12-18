import Foundation

/// Posten/Bring sitt sporings-API (developer.bring.com). Krever gratis Mybring-konto:
/// Mybring-brukernavn (e-post) + API-nøkkel, lagret i Keychain.
enum BringAPI {
    static let uidName = "bring-uid"
    static let keyName = "bring-key"
    static var configured: Bool { !(Keychain.get(uidName) ?? "").isEmpty && !(Keychain.get(keyName) ?? "").isEmpty }

    struct Status {
        var text: String          // f.eks. «Kan hentes på Rema 1000 Strømmen»
        var place: String?
        var updated: String?      // yyyy-MM-dd
        var ready: Bool
        var delivered: Bool
        var product: String?
    }

    /// Posten/Bring-sendinger (og numre som ser slik ut, f.eks. 3707…, 70…, LA123456789NO).
    static func handles(_ s: Shipment) -> Bool {
        let c = s.carrier.lowercased()
        if c.contains("posten") || c.contains("bring") { return true }
        let n = s.number.uppercased()
        return n.hasSuffix("NO") && n.count == 13 || n.hasPrefix("3707") || n.hasPrefix("70")
    }

    static func track(_ number: String) async throws -> Status? {
        guard let uid = Keychain.get(uidName), let key = Keychain.get(keyName), !uid.isEmpty, !key.isEmpty else { return nil }
        var c = URLComponents(string: "https://api.bring.com/tracking/api/v2/tracking.json")!
        c.queryItems = [.init(name: "q", value: number), .init(name: "lang", value: "no")]
        var req = URLRequest(url: c.url!)
        req.setValue(uid, forHTTPHeaderField: "X-Mybring-API-Uid")
        req.setValue(key, forHTTPHeaderField: "X-Mybring-API-Key")
        req.setValue("https://github.com/5kau/Dagen-app", forHTTPHeaderField: "X-Bring-Client-URL")
        req.setValue("application/json", forHTTPHeaderField: "accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw BringError.auth }
        guard code == 200, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let consignment = (json["consignmentSet"] as? [[String: Any]])?.first,
              consignment["error"] == nil,
              let pkg = (consignment["packageSet"] as? [[String: Any]])?.first else { return nil }

        let events = (pkg["eventSet"] as? [[String: Any]] ?? [])
            .sorted { ($0["dateIso"] as? String ?? "") > ($1["dateIso"] as? String ?? "") }
        let last = events.first
        let status = (last?["status"] as? String ?? "").uppercased()
        var text = (last?["description"] as? String) ?? (pkg["statusDescription"] as? String) ?? "Ukjent status"
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let city = last?["city"] as? String
        let date = (last?["dateIso"] as? String).map { String($0.prefix(10)) }
        let ready = status.contains("READY_FOR_PICKUP") || status.contains("NOTIFICATION_SENT")
        let delivered = status == "DELIVERED" || status.contains("DELIVERED_SENDER") || status.contains("COLLECTED") && !ready
        return Status(text: text, place: city?.capitalized, updated: date, ready: ready && !delivered,
                      delivered: delivered, product: pkg["productName"] as? String)
    }

    enum BringError: LocalizedError {
        case auth
        var errorDescription: String? { "Bring godtok ikke brukernavn/API-nøkkel. Sjekk dem i ⚙︎." }
    }
}

extension PackageStore {
    /// Oppdaterer Posten/Bring-pakker direkte fra Bring (raskt, uten AI). Trygt å kjøre ofte.
    func refreshBring() async {
        guard BringAPI.configured else { return }
        let before = Set(items.filter { $0.ready == true }.map(\.id))
        var changed = false
        for (i, s) in items.enumerated() where BringAPI.handles(s) && s.delivered != true {
            do {
                guard let st = try await BringAPI.track(s.number), i < items.count, items[i].id == s.id else { continue }
                var n = items[i]
                n.status = st.text
                n.updated = st.updated ?? n.updated
                n.ready = st.ready
                n.delivered = st.delivered
                if st.ready, (n.pickup ?? "").isEmpty, let p = st.place { n.pickup = p }
                n.bring = true
                if n != items[i] { items[i] = n; changed = true }
            } catch {
                self.error = error.localizedDescription
                break
            }
        }
        if changed {
            UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "packages-v1")
            for s in items where s.ready == true && !before.contains(s.id) { await notifyReady(s) }
        }
        UserDefaults.standard.set(Date.now, forKey: "packages-bring-at")
    }

    /// Legger til et sporingsnummer Oliver har skrevet inn selv.
    func addManual(_ raw: String) async {
        let number = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        guard number.count >= 8, !items.contains(where: { $0.number.uppercased() == number }) else { return }
        var s = Shipment(carrier: "Posten/Bring", number: number)
        s.status = "Henter status …"
        s.manual = true
        items.insert(s, at: 0)
        saveManual()
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "packages-v1")
        await refreshBring()
    }

    func removeShipment(_ id: String) {
        items.removeAll { $0.id == id }
        saveManual()
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "packages-v1")
    }

    func saveManual() {
        UserDefaults.standard.set(try? JSONEncoder().encode(items.filter { $0.manual == true }), forKey: "packages-manual-v1")
    }

    /// Etter synk: ta med pakkenumre som ble lagt til på den andre enheten.
    func mergeManual() {
        let have = Set(items.map { $0.number.uppercased() })
        let new = manualItems.filter { !have.contains($0.number.uppercased()) }
        let wanted = Set(manualItems.map { $0.number.uppercased() })
        items.removeAll { $0.manual == true && !wanted.contains($0.number.uppercased()) }
        guard !new.isEmpty else { return }
        items.insert(contentsOf: new, at: 0)
        Task { await refreshBring() }
    }

    var manualItems: [Shipment] {
        (UserDefaults.standard.data(forKey: "packages-manual-v1")).flatMap { try? JSONDecoder().decode([Shipment].self, from: $0) } ?? []
    }
}
