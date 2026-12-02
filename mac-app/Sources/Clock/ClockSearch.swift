import Foundation

/// One row of the bundled GeoNames cities dataset.
struct ClockCityRecord: Equatable {
    var name: String
    var admin1: String
    var country: String
    var timeZoneID: String
    var latitude: Double
    var longitude: Double
    var population: Int
}

/// A single search hit. `isTimeZoneOnly` is true for hits that came from a time
/// zone identifier or abbreviation rather than a city (no coordinates).
struct ClockSearchResult: Identifiable, Equatable {
    var id: String { "\(timeZoneID)|\(name)" }
    var name: String
    var detail: String
    var timeZoneID: String
    var latitude: Double?
    var longitude: Double?
    var population: Int
    var isTimeZoneOnly: Bool

    func toPlace(order: Int = 0) -> ClockPlace {
        ClockPlace(
            name: name,
            timeZoneID: timeZoneID,
            detail: detail.isEmpty ? nil : detail,
            latitude: latitude,
            longitude: longitude,
            population: population,
            order: order
        )
    }
}

/// Lazily-loaded, parsed-once index over the bundled cities.tsv. The TSV is
/// parsed on first search and can be freed when the add sheet closes.
final class ClockCityIndex {
    static let shared = ClockCityIndex()

    private(set) var records: [ClockCityRecord] = []
    private var loaded = false

    /// Load cities.tsv from the app bundle (or an injected TSV string in tests).
    func load(tsv: String? = nil) {
        guard !loaded else { return }
        loaded = true
        let text: String
        if let tsv = tsv {
            text = tsv
        } else if let url = Bundle.main.url(forResource: "cities", withExtension: "tsv"),
                  let data = try? Data(contentsOf: url),
                  let s = String(data: data, encoding: .utf8) {
            text = s
        } else {
            text = ""
        }
        records = Self.parseTSV(text)
    }

    /// Free the parsed dataset (called when the add-place sheet closes).
    func unload() {
        records = []
        loaded = false
    }

    /// Parse TSV lines: name \t admin1 \t country \t tzid \t lat \t lon \t pop.
    /// Header line (if present) is skipped.
    static func parseTSV(_ text: String) -> [ClockCityRecord] {
        var out: [ClockCityRecord] = []
        out.reserveCapacity(20000)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 7 else { continue }
            let name = String(cols[0])
            if name == "name" { continue } // header
            guard let lat = Double(cols[4]), let lon = Double(cols[5]),
                  let pop = Int(cols[6]) else { continue }
            out.append(ClockCityRecord(
                name: name,
                admin1: String(cols[1]),
                country: String(cols[2]),
                timeZoneID: String(cols[3]),
                latitude: lat, longitude: lon, population: pop
            ))
        }
        return out
    }
}

/// Ranking + matching for offline place search. Pure functions for tests.
enum ClockSearch {

    /// Common time-zone abbreviations mapped to a representative IANA id.
    /// Ambiguous abbreviations resolve to the most common zone for this app.
    static let abbreviations: [String: String] = [
        "utc": "UTC", "gmt": "GMT", "z": "UTC",
        "est": "America/New_York", "edt": "America/New_York",
        "cst": "America/Chicago", "cdt": "America/Chicago",
        "mst": "America/Denver", "mdt": "America/Denver",
        "pst": "America/Los_Angeles", "pdt": "America/Los_Angeles",
        "akst": "America/Anchorage", "akdt": "America/Anchorage",
        "hst": "Pacific/Honolulu",
        "ist": "Asia/Kolkata",
        "jst": "Asia/Tokyo",
        "kst": "Asia/Seoul",
        "cct": "Asia/Shanghai",
        "hkt": "Asia/Hong_Kong",
        "sgt": "Asia/Singapore",
        "ist2": "Asia/Kolkata",
        "pkt": "Asia/Karachi",
        "ist_in": "Asia/Kolkata",
        "cet": "Europe/Paris", "cest": "Europe/Paris",
        "eet": "Europe/Athens", "eest": "Europe/Athens",
        "wet": "Europe/Lisbon", "west": "Europe/Lisbon",
        "bst": "Europe/London",
        "gmt0": "Europe/London",
        "msk": "Europe/Moscow",
        "aest": "Australia/Sydney", "aedt": "Australia/Sydney",
        "acst": "Australia/Adelaide", "acdt": "Australia/Adelaide",
        "awst": "Australia/Perth",
        "nzst": "Pacific/Auckland", "nzdt": "Pacific/Auckland",
        " ist ": "Asia/Kolkata",
    ]

    /// Score a candidate against the query. Higher = better.
    /// Returns nil when there's no match.
    static func score(name: String, detail: String, query: String) -> Int? {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return nil }
        let n = name.lowercased()
        let d = detail.lowercased()
        if n == q { return 1000 }
        if n.hasPrefix(q) { return 800 }
        if n.contains(q) { return 500 }
        if d.contains(q) { return 300 }
        return nil
    }

    /// Search city records + time zones + abbreviations.
    /// Empty query returns the most populous cities (a sensible default list).
    static func search(_ query: String, cities: [ClockCityRecord],
                       limit: Int = 30) -> [ClockSearchResult] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var results: [(result: ClockSearchResult, rank: Int, pop: Int)] = []

        if q.isEmpty {
            // Default: top cities by population.
            for c in cities.sorted(by: { $0.population > $1.population }).prefix(limit) {
                results.append((cityResult(c), 0, c.population))
            }
            return results.sorted { $0.pop > $1.pop }.map { $0.result }
        }

        // City matches.
        for c in cities {
            let detail = "\(c.admin1), \(c.country)"
            if let s = score(name: c.name, detail: detail, query: q) {
                results.append((cityResult(c), s, c.population))
            }
        }

        // Time zone identifier matches (e.g. "new york", "korea").
        var tzSeen = Set<String>()
        for tzid in TimeZone.knownTimeZoneIdentifiers {
            let parts = tzid.split(separator: "/")
            let leaf = parts.last.map(String.init) ?? tzid
            let leafSpaced = leaf.replacingOccurrences(of: "_", with: " ")
            if leafSpaced.lowercased().contains(q) || tzid.lowercased().contains(q) {
                tzSeen.insert(tzid)
                let disp = leafSpaced
                results.append((ClockSearchResult(
                    name: disp, detail: tzid, timeZoneID: tzid,
                    latitude: nil, longitude: nil, population: 0,
                    isTimeZoneOnly: true
                ), 400, 0))
            }
        }

        // Abbreviation matches.
        if let tzid = abbreviations[q] {
            if !tzSeen.contains(tzid) {
                results.append((ClockSearchResult(
                    name: q.uppercased(), detail: tzid, timeZoneID: tzid,
                    latitude: nil, longitude: nil, population: 0,
                    isTimeZoneOnly: true
                ), 900, 0))
            }
        }

        // Deduplicate: prefer city records over tz-only for the same zone+name.
        var bestByKey: [String: (result: ClockSearchResult, rank: Int, pop: Int)] = [:]
        for r in results {
            let key = "\(r.result.timeZoneID)|\(r.result.name.lowercased())"
            if let existing = bestByKey[key] {
                // Prefer non-tz-only (city) and higher rank/pop.
                let better = (!r.result.isTimeZoneOnly && existing.result.isTimeZoneOnly)
                    || (r.result.isTimeZoneOnly == existing.result.isTimeZoneOnly && (r.rank > existing.rank || (r.rank == existing.rank && r.pop > existing.pop)))
                if better { bestByKey[key] = r }
            } else {
                bestByKey[key] = r
            }
        }

        return bestByKey.values
            .sorted {
                if $0.rank != $1.rank { return $0.rank > $1.rank }
                return $0.pop > $1.pop
            }
            .prefix(limit)
            .map { $0.result }
    }

    private static func cityResult(_ c: ClockCityRecord) -> ClockSearchResult {
        ClockSearchResult(
            name: c.name,
            detail: "\(c.admin1), \(c.country)",
            timeZoneID: c.timeZoneID,
            latitude: c.latitude, longitude: c.longitude,
            population: c.population, isTimeZoneOnly: false
        )
    }
}
