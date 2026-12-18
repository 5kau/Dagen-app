import Foundation

extension Date {
    /// Ukenummer etter ISO 8601 (mandag først, som i Norge).
    var isoWeek: Int { Calendar(identifier: .iso8601).component(.weekOfYear, from: self) }
}
