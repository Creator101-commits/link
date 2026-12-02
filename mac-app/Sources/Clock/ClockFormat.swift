import Foundation

/// Pure formatting helpers for the Clock feature. No AppKit so they unit-test
/// cleanly. All times are produced in a target place's time zone.
enum ClockFormat {

    enum DayDisplay: String, Codable, CaseIterable {
        case relative, weekday, date
        var title: String {
            switch self {
            case .relative: return "Relative"
            case .weekday: return "Weekday"
            case .date: return "Date"
            }
        }
    }

    enum TextSize: String, Codable, CaseIterable {
        case standard, larger
        var title: String { self == .standard ? "Standard" : "Larger" }
        var pointSize: CGFloat { self == .standard ? 12 : 14 }
    }

    enum MenuBarMode: String, Codable, CaseIterable {
        case standard, compact
        var title: String { self == .standard ? "Standard" : "Compact" }
    }

    enum ScrollerRange: String, Codable, CaseIterable {
        case oneDay = "1d", twoDays = "2d", oneWeek = "1w", twoWeeks = "2w", oneMonth = "1mo"
        var title: String {
            switch self {
            case .oneDay: return "1 day"
            case .twoDays: return "2 days"
            case .oneWeek: return "1 week"
            case .twoWeeks: return "2 weeks"
            case .oneMonth: return "1 month"
            }
        }
        /// Half-width of the scroller in seconds (the slider spans -range...+range).
        var halfSpanSeconds: TimeInterval {
            switch self {
            case .oneDay: return 24 * 3600
            case .twoDays: return 2 * 24 * 3600
            case .oneWeek: return 7 * 24 * 3600
            case .twoWeeks: return 14 * 24 * 3600
            case .oneMonth: return 30 * 24 * 3600
            }
        }
    }

    // MARK: - Time of day

    /// "3:41 PM" / "15:41" / with optional seconds "3:41:07 PM".
    static func timeString(date: Date, timeZone: TimeZone,
                           use24Hour: Bool, showSeconds: Bool) -> String {
        let f = DateFormatter()
        f.timeZone = timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = use24Hour
            ? (showSeconds ? "HH:mm:ss" : "HH:mm")
            : (showSeconds ? "h:mm:ss a" : "h:mm a")
        return f.string(from: date)
    }

    // MARK: - Offset between two zones, in whole minutes (place - reference).

    /// Signed offset of `place` relative to `reference`, rounded to the minute.
    /// Positive means the place is ahead.
    static func offsetMinutes(place: TimeZone, reference: TimeZone, date: Date) -> Int {
        let a = place.secondsFromGMT(for: date)
        let b = reference.secondsFromGMT(for: date)
        return Int((Double(a - b) / 60.0).rounded())
    }

    /// Row subtitle offset: "3h ahead", "5h 30m behind", "Same time".
    static func offsetLabel(minutes: Int) -> String {
        if minutes == 0 { return "Same time" }
        let absMin = abs(minutes)
        let h = absMin / 60
        let m = absMin % 60
        var span = ""
        if h > 0 { span += "\(h)h" }
        if m > 0 { span += (span.isEmpty ? "" : " ") + "\(m)m" }
        if span.isEmpty { span = "0m" }
        return minutes > 0 ? "\(span) ahead" : "\(span) behind"
    }

    /// Compact signed offset for menu bar / tests: "+5:30", "-3", "+0".
    static func offsetShort(minutes: Int) -> String {
        if minutes == 0 { return "Same time" }
        let sign = minutes > 0 ? "+" : "-"
        let a = abs(minutes)
        let h = a / 60
        let m = a % 60
        if h == 0 { return "\(sign)\(m)m" }
        if m == 0 { return "\(sign)\(h)h" }
        return "\(sign)\(h):\(String(format: "%02d", m))"
    }

    // MARK: - Day label

    /// "Today"/"Tomorrow"/"Yesterday" (relative), weekday name, or "MMM d".
    /// Compares the place's local calendar day to the reference (Home) day.
    static func dayLabel(date: Date, place: TimeZone, reference: TimeZone,
                         mode: DayDisplay, calendar: Calendar = .current) -> String {
        switch mode {
        case .weekday:
            var c = calendar; c.timeZone = place
            let wd = c.component(.weekday, from: date)
            return weekdayName(wd)
        case .date:
            var c = calendar; c.timeZone = place
            let comps = c.dateComponents([.month, .day], from: date)
            guard let mo = comps.month, let da = comps.day else { return "" }
            return "\(monthAbbrev(mo)) \(da)"
        case .relative:
            let diff = dayDifference(date: date, place: place, reference: reference, calendar: calendar)
            switch diff {
            case -1: return "Yesterday"
            case 0: return "Today"
            case 1: return "Tomorrow"
            default:
                var c = calendar; c.timeZone = place
                let comps = c.dateComponents([.month, .day], from: date)
                guard let mo = comps.month, let da = comps.day else { return "" }
                return "\(monthAbbrev(mo)) \(da)"
            }
        }
    }

    /// Whole-day difference between the place's local calendar day and the
    /// reference's, for `date`. Positive = place is a later day than reference.
    /// Compares the local Y/M/D in each zone (not start-of-day instants, which
    /// sit at different UTC offsets and would mislabel same-day zones).
    static func dayDifference(date: Date, place: TimeZone, reference: TimeZone,
                              calendar: Calendar = .current) -> Int {
        var pc = calendar; pc.timeZone = place
        var rc = calendar; rc.timeZone = reference
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let p = pc.dateComponents([.year, .month, .day], from: date)
        let r = rc.dateComponents([.year, .month, .day], from: date)
        guard let pDate = utc.date(from: DateComponents(year: p.year, month: p.month, day: p.day)),
              let rDate = utc.date(from: DateComponents(year: r.year, month: r.month, day: r.day)) else { return 0 }
        return utc.dateComponents([.day], from: rDate, to: pDate).day ?? 0
    }

    private static func weekdayName(_ wd: Int) -> String {
        // Calendar weekday: 1=Sun ... 7=Sat
        let names = ["", "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        return names[wd]
    }

    private static func monthAbbrev(_ m: Int) -> String {
        let names = ["", "Jan", "Feb", "Mar", "Apr", "May", "Jun",
                     "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return names[m]
    }

    // MARK: - Menu bar text

    /// Standard mode single line: "NYC 3:41 PM | LDN 8:41 PM".
    /// `names`/`days`/`dates` control which parts appear per place.
    static func menuBarStandard(places: [(label: String, date: Date, tz: TimeZone)],
                                reference: TimeZone,
                                use24Hour: Bool, showSeconds: Bool,
                                showName: Bool, showDay: Bool, showDate: Bool) -> String {
        places.map { p in
            var parts: [String] = []
            if showName { parts.append(p.label) }
            var t = timeString(date: p.date, timeZone: p.tz, use24Hour: use24Hour, showSeconds: showSeconds)
            if showDay {
                t += " " + dayLabel(date: p.date, place: p.tz, reference: reference,
                                    mode: .weekday)
            }
            if showDate {
                var c = Calendar.current; c.timeZone = p.tz
                let comps = c.dateComponents([.month, .day], from: p.date)
                if let mo = comps.month, let da = comps.day {
                    t += " " + monthAbbrev(mo) + " \(da)"
                }
            }
            parts.append(t)
            return parts.joined(separator: " ")
        }.joined(separator: " | ")
    }

    /// Clocker's crowded hint shown when 3+ places are in the menu bar.
    static let crowdedHint = "Menu bar is crowded; macOS may hide some items."

    // MARK: - Timer boundaries (wall-clock aligned, testable)

    /// Start of the next minute strictly after `date` (whole-second precision,
    /// UTC-based so it doesn't depend on the local calendar's DST quirks).
    /// Strictly-after: landing exactly on a boundary yields the following one.
    static func nextMinuteStart(after date: Date = Date()) -> Date {
        let t = date.timeIntervalSince1970
        let boundary = (t / 60).rounded(.up) * 60
        return Date(timeIntervalSince1970: boundary > t ? boundary : boundary + 60)
    }

    /// Start of the next second strictly after `date`.
    static func nextSecondStart(after date: Date = Date()) -> Date {
        let t = date.timeIntervalSince1970
        let boundary = t.rounded(.up)
        return Date(timeIntervalSince1970: boundary > t ? boundary : boundary + 1)
    }

    /// Tolerance for a repeating timer: ~10% of the interval, min 0.05 s.
    static func timerTolerance(interval: TimeInterval) -> TimeInterval {
        max(0.05, interval * 0.1)
    }

    /// Compact menu-bar rendering: split the standard "A | B" line into one
    /// place per line for the two-line compact mode.
    static func compactLines(_ standard: String) -> String {
        standard.components(separatedBy: " | ").joined(separator: "\n")
    }
}
