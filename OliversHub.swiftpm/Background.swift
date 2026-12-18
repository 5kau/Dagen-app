import SwiftUI
import BackgroundTasks
import UserNotifications

/// Oppdaterer appen når den er lukket.
/// - Rask oppdatering (ca. hver time, når iOS tillater): kalender → 06:30-varselet, og nye «kan hentes»-e-poster.
/// - Lang jobb om natten (helst mens telefonen lader): lager dagsbriefen og sjekker pakkene grundig.
enum Background {
    static let refreshID = "no.oliver.hub.refresh"
    static let nightID = "no.oliver.hub.night"

    /// Må kalles mens appen starter.
    static func register() {
        if ProcessInfo.processInfo.isiOSAppOnMac { return }   // Macen holder seg oppdatert mens appen er åpen
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshID, using: nil) { task in
            scheduleRefresh()
            let work = Task { @MainActor in
                await quick()
                task.setTaskCompleted(success: !Task.isCancelled)
            }
            task.expirationHandler = { work.cancel() }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: nightID, using: nil) { task in
            scheduleNight()
            let work = Task { @MainActor in
                await quick()
                await night()
                task.setTaskCompleted(success: !Task.isCancelled)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    static func scheduleAll() {
        if ProcessInfo.processInfo.isiOSAppOnMac { return }
        scheduleRefresh(); scheduleNight()
    }

    static func scheduleRefresh() {
        let r = BGAppRefreshTaskRequest(identifier: refreshID)
        r.earliestBeginDate = .now.addingTimeInterval(60 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    static func scheduleNight() {
        let r = BGProcessingTaskRequest(identifier: nightID)
        r.requiresNetworkConnectivity = true
        let cal = Calendar.current
        var start = cal.date(bySettingHour: 4, minute: 30, second: 0, of: .now) ?? .now
        if start < .now { start = cal.date(byAdding: .day, value: 1, to: start) ?? start }
        r.earliestBeginDate = start
        try? BGTaskScheduler.shared.submit(r)
    }

    /// Rask: fersk kalender inn i morgenvarselet, og varsel om pakker som kan hentes.
    @MainActor static func quick() async {
        guard GoogleAuth.shared.signedIn else { return }
        if let events = try? await GoogleAPI.events() {
            await DailyBrief.scheduleNotifications(events: events)
        }
        await checkPickups()
        await PackageStore.shared.refreshBring()
        UserDefaults.standard.set(Date.now, forKey: "bg-last-run")
    }

    /// Lang: dagsbrief klar før du våkner, og full pakkesjekk.
    @MainActor static func night() async {
        guard Keychain.get(ClaudeClient.keyName) != nil else { return }
        if Calendar.current.component(.hour, from: .now) >= 4, !DailyBrief.shared.isToday {
            await DailyBrief.shared.generate()
        }
        await PackageStore.shared.refresh()
    }

    /// Ser etter nye e-poster om pakker som kan hentes (uten AI, så det går raskt).
    @MainActor static func checkPickups() async {
        let q = "newer_than:2d (\"kan hentes\" OR \"klar til henting\" OR \"klar for henting\" OR hentekode OR \"ready for pickup\" OR \"ready for collection\")"
        var c = URLComponents(string: GoogleAPI.mailBase)!
        c.queryItems = [.init(name: "q", value: q), .init(name: "maxResults", value: "5")]
        guard let list = try? await GoogleAPI.get(c.url!.absoluteString),
              let msgs = list["messages"] as? [[String: Any]] else { return }
        var seen = Set(UserDefaults.standard.stringArray(forKey: "pickup-seen") ?? [])
        for m in msgs {
            guard let id = m["id"] as? String, !seen.contains(id),
                  let d = try? await GoogleAPI.get("\(GoogleAPI.mailBase)/\(id)?format=metadata&metadataHeaders=From&metadataHeaders=Subject")
            else { continue }
            seen.insert(id)
            let headers = (d["payload"] as? [String: Any])?["headers"] as? [[String: Any]] ?? []
            let subject = headers.first { $0["name"] as? String == "Subject" }?["value"] as? String ?? "Pakke"
            let content = UNMutableNotificationContent()
            content.title = "📦 Pakke kan hentes"
            content.body = subject + ((d["snippet"] as? String).map { "\n" + String($0.prefix(120)) } ?? "")
            content.sound = .default
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "pickup-\(id)", content: content, trigger: nil))
        }
        UserDefaults.standard.set(Array(seen.suffix(200)), forKey: "pickup-seen")
    }
}
