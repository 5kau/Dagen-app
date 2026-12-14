import SwiftUI
import CoreLocation
import MapKit

/// Posisjon én gang (med tidsavbrudd). Husker siste posisjon som reserve.
enum LocationService {
    static func current() async -> CLLocation? {
        let fresh = await withTaskGroup(of: CLLocation?.self) { g -> CLLocation? in
            g.addTask { await firstFix() }
            g.addTask { try? await Task.sleep(for: .seconds(8)); return nil }
            let r = await g.next() ?? nil
            g.cancelAll()
            return r
        }
        if let l = fresh {
            UserDefaults.standard.set([l.coordinate.latitude, l.coordinate.longitude], forKey: "last-location")
            return l
        }
        if let a = UserDefaults.standard.array(forKey: "last-location") as? [Double], a.count == 2 {
            return CLLocation(latitude: a[0], longitude: a[1])
        }
        return nil
    }

    private static func firstFix() async -> CLLocation? {
        let session = CLServiceSession(authorization: .whenInUse)
        defer { session.invalidate() }
        do {
            for try await u in CLLocationUpdate.liveUpdates() {
                if let l = u.location { return l }
                if u.authorizationDenied || u.authorizationDeniedGlobally || u.authorizationRestricted { return nil }
            }
        } catch {}
        return nil
    }
}

struct WeatherHour {
    let time: Date
    let temp: Double
    let symbol: String   // f.eks. "lightrain" (uten _day/_night)
    let rain: Double     // mm neste time
    let wind: Double     // m/s
}

/// Værvarsel fra Meteorologisk institutt (samme data som yr.no). Gratis, ingen nøkkel.
enum WeatherAPI {
    private static var cache: (key: String, at: Date, hours: [WeatherHour])?

    static func forecast(_ loc: CLLocation) async throws -> [WeatherHour] {
        let lat = (loc.coordinate.latitude * 1000).rounded() / 1000
        let lon = (loc.coordinate.longitude * 1000).rounded() / 1000
        let key = "\(lat),\(lon)"
        if let c = cache, c.key == key, Date.now.timeIntervalSince(c.at) < 1800 { return c.hours }

        var req = URLRequest(url: URL(string: "https://api.met.no/weatherapi/locationforecast/2.0/compact?lat=\(lat)&lon=\(lon)")!)
        req.setValue("Dagen/0.1 (personlig iOS-app)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = json["properties"] as? [String: Any],
              let series = props["timeseries"] as? [[String: Any]] else {
            throw URLError(.badServerResponse)
        }
        let iso = ISO8601DateFormatter()
        let hours: [WeatherHour] = series.prefix(36).compactMap { s in
            guard let t = (s["time"] as? String).flatMap(iso.date(from:)),
                  let d = s["data"] as? [String: Any],
                  let inst = ((d["instant"] as? [String: Any])?["details"]) as? [String: Any],
                  let temp = inst["air_temperature"] as? Double else { return nil }
            let next = (d["next_1_hours"] ?? d["next_6_hours"]) as? [String: Any]
            let sym = ((next?["summary"] as? [String: Any])?["symbol_code"] as? String) ?? "cloudy"
            let rain = ((next?["details"] as? [String: Any])?["precipitation_amount"] as? Double) ?? 0
            return WeatherHour(time: t, temp: temp, symbol: sym.components(separatedBy: "_").first ?? sym,
                               rain: rain, wind: inst["wind_speed"] as? Double ?? 0)
        }
        cache = (key, .now, hours)
        return hours
    }

    static func sfSymbol(_ s: String) -> String {
        switch s {
        case "clearsky": return "sun.max.fill"
        case "fair", "partlycloudy": return "cloud.sun.fill"
        case "cloudy": return "cloud.fill"
        case "fog": return "cloud.fog.fill"
        case let x where x.contains("thunder"): return "cloud.bolt.rain.fill"
        case let x where x.contains("sleet"): return "cloud.sleet.fill"
        case let x where x.contains("snow"): return "cloud.snow.fill"
        case let x where x.contains("showers"): return "cloud.sun.rain.fill"
        case let x where x.contains("heavyrain"): return "cloud.heavyrain.fill"
        case let x where x.contains("rain"): return "cloud.rain.fill"
        default: return "cloud.fill"
        }
    }

    static func norsk(_ s: String) -> String {
        switch s {
        case "clearsky": return "klarvær"
        case "fair": return "lettskyet"
        case "partlycloudy": return "delvis skyet"
        case "cloudy": return "skyet"
        case "fog": return "tåke"
        case let x where x.contains("thunder"): return "torden"
        case let x where x.contains("sleet"): return "sludd"
        case let x where x.contains("snow"): return x.contains("showers") ? "snøbyger" : "snø"
        case let x where x.contains("showers"): return "regnbyger"
        case let x where x.contains("heavyrain"): return "kraftig regn"
        case let x where x.contains("lightrain"): return "lett regn"
        case let x where x.contains("rain"): return "regn"
        default: return s
        }
    }

    static func placeName(_ loc: CLLocation) async -> String? {
        (try? await CLGeocoder().reverseGeocodeLocation(loc))?.first.flatMap { $0.locality ?? $0.name }
    }

    /// Kort tekst for resten av dagen (brukes av dagsbrief og assistent).
    static func summaryText(hours: [WeatherHour], place: String?) -> String {
        guard let now = hours.first else { return "Ingen værdata." }
        let end = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: .now) ?? .now
        let today = hours.filter { $0.time <= end }
        let rest = today.isEmpty ? Array(hours.prefix(12)) : today
        let lo = rest.map(\.temp).min() ?? now.temp, hi = rest.map(\.temp).max() ?? now.temp
        let rainSum = rest.reduce(0) { $0 + $1.rain }
        let tf = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute()
        var lines = ["Vær\(place.map { " i \($0)" } ?? ""): nå \(Int(now.temp.rounded()))° og \(norsk(now.symbol)), vind \(Int(now.wind.rounded())) m/s.",
                     "Resten av dagen: \(Int(lo.rounded()))° til \(Int(hi.rounded()))°, totalt \(String(format: "%.1f", rainSum)) mm nedbør."]
        if let wet = rest.first(where: { $0.rain >= 0.3 }), wet.time > now.time {
            lines.append("Nedbør fra ca. kl. \(wet.time.formatted(tf)).")
        }
        let marks = rest.filter { [8, 12, 16, 20].contains(Calendar.current.component(.hour, from: $0.time)) }
        if !marks.isEmpty {
            lines.append(marks.map { "kl. \($0.time.formatted(tf)) \(Int($0.temp.rounded()))° \(norsk($0.symbol))" }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }
}

/// Reisetid med Apple Kart.
enum TravelAPI {
    struct Result { let name: String; let car: TimeInterval?; let transit: TimeInterval?; let walk: TimeInterval?; let km: Double }

    static func eta(to place: String, from loc: CLLocation) async throws -> Result {
        let search = MKLocalSearch.Request()
        search.naturalLanguageQuery = place
        search.region = MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 80_000, longitudinalMeters: 80_000)
        guard let dest = try await MKLocalSearch(request: search).start().mapItems.first else {
            throw NSError(domain: "Dagen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Fant ikke «\(place)» i Kart."])
        }
        func time(_ type: MKDirectionsTransportType) async -> (TimeInterval, Double)? {
            let r = MKDirections.Request()
            r.source = MKMapItem.forCurrentLocation()
            r.destination = dest
            r.transportType = type
            guard let e = try? await MKDirections(request: r).calculateETA() else { return nil }
            return (e.expectedTravelTime, e.distance)
        }
        let car = await time(.automobile)
        let transit = await time(.transit)
        let km = (car?.1 ?? transit?.1 ?? 0) / 1000
        let walk = km > 0 && km < 4 ? await time(.walking) : nil
        return Result(name: dest.name ?? place, car: car?.0, transit: transit?.0, walk: walk?.0, km: km)
    }

    static func minutes(_ t: TimeInterval?) -> String? { t.map { "\(Int(($0 / 60).rounded())) min" } }

    /// Tekst for en reise, med når han bør dra hvis ankomst er kjent.
    static func text(_ r: Result, arrive: Date?) -> String {
        var parts: [String] = []
        if let c = minutes(r.car) { parts.append("bil \(c)") }
        if let t = minutes(r.transit) { parts.append("kollektivt \(t)") }
        if let w = minutes(r.walk) { parts.append("gå \(w)") }
        var s = "Reise til \(r.name) (\(String(format: "%.1f", r.km)) km): " + (parts.isEmpty ? "fant ingen rute" : parts.joined(separator: ", ")) + "."
        if let arrive, let best = [r.car, r.transit, r.walk].compactMap({ $0 }).min() {
            let leave = arrive.addingTimeInterval(-best - 10 * 60)
            s += " Dra senest kl. \(leave.formatted(date: .omitted, time: .shortened)) for å være der 10 min før."
        }
        return s
    }
}

/// Vær og reisetid samlet for dagsbriefen og varselet.
@MainActor
final class DayContext: ObservableObject {
    static let shared = DayContext()
    @Published var hours: [WeatherHour] = []
    @Published var place: String?
    @Published var travel: String?
    @Published var leave: String?
    @Published var failed = false
    private var loadedAt: Date?

    /// Henter på nytt bare hvis det er mer enn 15 min siden sist.
    func ensure() async {
        if let t = loadedAt, Date.now.timeIntervalSince(t) < 900, !hours.isEmpty { return }
        await load()
    }

    func load(events: [HubEvent]? = nil) async {
        loadedAt = .now
        guard let loc = await LocationService.current() else { failed = true; return }
        do {
            hours = try await WeatherAPI.forecast(loc); failed = false
        } catch { failed = true }
        if place == nil { place = await WeatherAPI.placeName(loc) }

        var evs = events
        if evs == nil, GoogleAuth.shared.signedIn {
            let end = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: .now) ?? .now
            evs = try? await GoogleAPI.events(from: .now, to: end)
        }
        if let next = (evs ?? []).filter({ !$0.allDay && $0.start > .now && Calendar.current.isDateInToday($0.start) && !($0.place ?? "").isEmpty })
            .sorted(by: { $0.start < $1.start }).first,
           let r = try? await TravelAPI.eta(to: next.place!, from: loc) {
            travel = "Neste avtale med sted: «\(next.title)» kl. \(next.start.formatted(date: .omitted, time: .shortened)). " + TravelAPI.text(r, arrive: next.start)
            if let best = [r.car, r.transit, r.walk].compactMap({ $0 }).min() {
                let go = next.start.addingTimeInterval(-best - 10 * 60)
                leave = "Dra kl. \(go.formatted(date: .omitted, time: .shortened)) til «\(next.title)» (\(TravelAPI.minutes(best) ?? "")"
                    + " reise)"
            } else { leave = nil }
        } else {
            travel = nil; leave = nil
        }
    }

    var text: String {
        var s = hours.isEmpty ? "Vær: ikke tilgjengelig (posisjon eller nett mangler)." : WeatherAPI.summaryText(hours: hours, place: place)
        if let travel { s += "\n" + travel }
        return s
    }
}

/// Liten værlinje øverst i dagsbriefen.
struct WeatherStrip: View {
    @ObservedObject private var ctx = DayContext.shared
    var body: some View {
        if let now = ctx.hours.first {
            let end = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: .now) ?? .now
            let rest = ctx.hours.filter { $0.time <= end }
            HStack(spacing: 10) {
                Image(systemName: WeatherAPI.sfSymbol(now.symbol)).symbolRenderingMode(.multicolor).font(.title2)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(Int(now.temp.rounded()))° \(WeatherAPI.norsk(now.symbol))").font(.subheadline.weight(.semibold))
                    if let lo = rest.map(\.temp).min(), let hi = rest.map(\.temp).max() {
                        Text("\(ctx.place.map { $0 + " · " } ?? "")\(Int(lo.rounded()))° / \(Int(hi.rounded()))°")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(Array(ctx.hours.dropFirst().prefix(8).enumerated()), id: \.offset) { _, h in
                            VStack(spacing: 2) {
                                Text(h.time.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)))).font(.caption2).foregroundStyle(.secondary)
                                Image(systemName: WeatherAPI.sfSymbol(h.symbol)).symbolRenderingMode(.multicolor).font(.caption)
                                Text("\(Int(h.temp.rounded()))°").font(.caption2.weight(.semibold))
                            }
                        }
                    }
                }
                .frame(maxWidth: 190)
            }
            if let t = ctx.leave {
                Label(t, systemImage: "car.fill")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
