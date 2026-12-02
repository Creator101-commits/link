import Foundation

/// Sunrise/sunset for a place, computed locally with the NOAA solar algorithm
/// (the same approximation weather services use; accurate to ~1-2 minutes).
/// Pure static functions so they can be unit tested without CoreLocation.
enum ClockSolar {
    /// Official sunrise/sunset zenith: 90.833° accounts for refraction and the
    /// solar disk's upper limb.
    private static let zenithDeg = 90.833

    /// Sunrise/sunset for `date` at `latitude`/`longitude`, returned as UTC
    /// instants (format them in the place's own time zone for display).
    /// `longitude` is degrees EAST of Greenwich (negative = west). `timeZone`
    /// selects which local calendar day "today" means for that place.
    /// Components are nil on polar day/night.
    static func sunTimes(latitude: Double, longitude: Double,
                         date: Date, timeZone: TimeZone) -> (sunrise: Date?, sunset: Date?) {
        guard let day = day(latitude: latitude, longitude: longitude,
                            date: date, timeZone: timeZone) else {
            return (nil, nil)
        }
        // day values are minutes past UTC midnight of the reference UTC day;
        // rebuild that UTC day from the place's local Y/M/D so the result lands
        // on the correct civil date regardless of timezone offset.
        var localCal = Calendar(identifier: .gregorian)
        localCal.timeZone = timeZone
        let comps = localCal.dateComponents([.year, .month, .day], from: date)
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(identifier: "UTC")!
        guard let localNoon = localCal.date(from: comps),
              let utcDay = utcCal.date(from: utcCal.dateComponents([.year, .month, .day],
                                                                   from: localNoon)) else {
            return (nil, nil)
        }
        // The solar day is keyed to the place's local date; use that date's UTC
        // calendar day as the anchor for converting minutes->instants.
        let anchor = utcDay
        func at(_ minutes: Double?) -> Date? {
            guard let m = minutes else { return nil }
            return anchor.addingTimeInterval(m * 60)
        }
        return (at(day.sunriseMinutes), at(day.sunsetMinutes))
    }

    /// Sunrise/sunset as minutes past UTC midnight of the reference day.
    /// `timeZone` picks the local calendar day used for the solar position.
    /// Returns nil components for polar day/night.
    static func day(latitude: Double, longitude: Double,
                    date: Date, timeZone: TimeZone) -> (sunriseMinutes: Double?, sunsetMinutes: Double?)? {
        // Day-of-year of the place's LOCAL calendar date (timezone only chooses
        // which month/day; the count itself is tz-independent).
        var localCal = Calendar(identifier: .gregorian)
        localCal.timeZone = timeZone
        let comps = localCal.dateComponents([.year, .month, .day], from: date)
        guard let y = comps.year, let mo = comps.month, let da = comps.day else { return nil }
        var probe = Calendar(identifier: .gregorian)
        probe.timeZone = TimeZone(identifier: "UTC")!
        guard let probeDate = probe.date(from: DateComponents(year: y, month: mo, day: da)),
              let dayOfYear = probe.ordinality(of: .day, in: .year, for: probeDate) else { return nil }

        let lat = latitude * .pi / 180
        let lon = longitude // degrees, east positive

        // Fractional year gamma (radians), evaluated at the day's start — the
        // standard NOAA sunrise/sunset approximation (~1-2 min accuracy).
        let gamma = 2 * .pi / 365 * Double(dayOfYear - 1)

        // Equation of time (minutes) and solar declination (radians).
        let eqtime = 229.18 * (0.000075
            + 0.001868 * cos(gamma) - 0.032077 * sin(gamma)
            - 0.014615 * cos(2 * gamma) - 0.040849 * sin(2 * gamma))
        let decl = 0.006918 - 0.399912 * cos(gamma) + 0.070257 * sin(gamma)
            - 0.006758 * cos(2 * gamma) + 0.000907 * sin(2 * gamma)
            - 0.002697 * cos(3 * gamma) + 0.00148 * sin(3 * gamma)

        let cosZenith = cos(zenithDeg * .pi / 180)
        let cosH = cosZenith / (cos(lat) * cos(decl)) - tan(lat) * tan(decl)
        // |cosH| > 1 => sun never reaches the zenith angle (polar day/night).
        if cosH > 1 || cosH < -1 {
            return (sunriseMinutes: nil, sunsetMinutes: nil)
        }

        let ha = acos(cosH) * 180 / .pi // degrees
        // NOAA: minutes past UTC midnight (may be <0 or >1440 for far zones).
        let sunrise = 720 - 4 * (lon + ha) - eqtime
        let sunset = 720 - 4 * (lon - ha) - eqtime
        return (sunriseMinutes: sunrise, sunsetMinutes: sunset)
    }

    /// Format a sunrise/sunset Date into the place's local wall-clock, honoring
    /// the user's 12/24h preference ("6:12 AM" or "06:12").
    static func formatTime(_ date: Date, timeZone: TimeZone, use24Hour: Bool) -> String {
        let f = DateFormatter()
        f.timeZone = timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = use24Hour ? "HH:mm" : "h:mm a"
        return f.string(from: date)
    }
}
