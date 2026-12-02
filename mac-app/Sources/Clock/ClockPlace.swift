import Foundation

/// A single clock place shown in the popover and (optionally) the menu bar.
/// Home is not stored; it is derived from the Mac's current time zone and is
/// always rendered first. Added places are persisted as JSON in UserDefaults.
struct ClockPlace: Codable, Identifiable, Equatable, Hashable {
    /// Stable identifier (UUID) so entries survive renames and reorders.
    var id: String
    /// Canonical place name (city or region), used for "sort by name".
    var name: String
    /// Optional user-chosen rename (nil = show `name`).
    var customLabel: String?
    /// IANA time zone identifier, e.g. "America/New_York".
    var timeZoneID: String
    /// Secondary geography for display/sort, e.g. "New York, United States".
    var detail: String?
    /// Coordinates for sunrise/sunset (city places only). Nil for plain tz.
    var latitude: Double?
    var longitude: Double?
    /// Population from the dataset, used to rank search results.
    var population: Int?
    /// Show this place's time in the menu bar.
    var showInMenuBar: Bool
    /// Manual ordering for drag-to-reorder (lower = higher).
    var order: Int

    init(id: String = UUID().uuidString,
         name: String,
         customLabel: String? = nil,
         timeZoneID: String,
         detail: String? = nil,
         latitude: Double? = nil,
         longitude: Double? = nil,
         population: Int? = nil,
         showInMenuBar: Bool = false,
         order: Int = 0) {
        self.id = id
        self.name = name
        self.customLabel = customLabel
        self.timeZoneID = timeZoneID
        self.detail = detail
        self.latitude = latitude
        self.longitude = longitude
        self.population = population
        self.showInMenuBar = showInMenuBar
        self.order = order
    }

    var timeZone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }

    /// Coordinates tuple for sunrise/sunset; nil unless both are present.
    var coordinates: (lat: Double, lon: Double)? {
        guard let la = latitude, let lo = longitude else { return nil }
        return (la, lo)
    }

    /// Effective display label: the custom rename when set, else the name.
    var displayLabel: String { customLabel ?? name }

    /// Apply a rename (trimmed, max 50 chars). Empty clears the custom label.
    mutating func rename(_ newLabel: String) {
        let trimmed = String(newLabel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(50))
        customLabel = trimmed.isEmpty ? nil : trimmed
    }
}

/// The implicit Home place: follows the Mac's current time zone and updates on
/// NSSystemTimeZoneDidChange. Rendered first, cannot be removed.
enum ClockHome {
    /// Snapshot-harness override so screenshots can pin Home to a fixed zone.
    static var snapshotTimeZoneID: String? = nil

    static var place: ClockPlace {
        let tz = snapshotTimeZoneID.flatMap { TimeZone(identifier: $0) } ?? TimeZone.current
        return ClockPlace(
            id: "__home__",
            name: "Home",
            timeZoneID: tz.identifier,
            detail: tz.localizedName(for: .standard, locale: .current) ?? tz.identifier,
            showInMenuBar: false,
            order: -1
        )
    }
}
