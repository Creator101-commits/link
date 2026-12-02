import Foundation

/// Parses free-text times like "3pm", "15:30", "3:30 pm", "9am tomorrow",
/// and "in <place>". Pure logic for unit testing.
enum ClockTimeParser {

    struct Parsed: Equatable {
        var hour: Int        // 0...23
        var minute: Int      // 0...59
        var dayOffset: Int   // -1 yesterday, 0 today, +1 tomorrow
        /// Text after "in ", e.g. a place label or city, used to pick the zone.
        var zoneQuery: String?
    }

    enum ParseError: Error, Equatable {
        case invalid
    }

    /// Parse `input`. Returns nil when it isn't a recognizable time.
    /// "in <place>" is stripped first and returned as `zoneQuery`.
    static func parse(_ input: String) -> Parsed? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }

        // Extract trailing "in <place>" (zone selector). Match the LAST " in "
        // that is followed by a word, so "3pm in new york" works.
        var zoneQuery: String? = nil
        if let range = s.range(of: " in ", options: .backwards),
           range.lowerBound != s.startIndex {
            let after = s[range.upperBound...]
            if !after.trimmingCharacters(in: .whitespaces).isEmpty {
                zoneQuery = String(after).trimmingCharacters(in: .whitespaces)
                s = String(s[..<range.lowerBound])
            }
        }

        // Day offset keywords.
        var dayOffset = 0
        for (word, off) in [("tomorrow", 1), ("yesterday", -1), ("today", 0)] {
            // word-boundary aware removal
            if let r = s.range(of: "\\b\(word)\\b", options: .regularExpression) {
                s.replaceSubrange(r, with: " ")
                dayOffset = off
                break
            }
        }
        s = s.trimmingCharacters(in: .whitespaces)

        // Special words.
        if s == "noon" { return Parsed(hour: 12, minute: 0, dayOffset: dayOffset, zoneQuery: zoneQuery) }
        if s == "midnight" { return Parsed(hour: 0, minute: 0, dayOffset: dayOffset, zoneQuery: zoneQuery) }

        // The remaining text must be ENTIRELY a time token (H[:MM][ampm]).
        // Anchoring rejects prose like "see you at 3" that merely contains a digit.
        guard let m = s.range(of: "^\\d{1,2}(:\\d{2})?\\s*(am|pm|a\\.m\\.|p\\.m\\.|a|p)?\\s*$",
                              options: .regularExpression) else { return nil }
        let token = String(s[m])
        guard let (hour, minute) = parseTimeToken(token) else { return nil }

        return Parsed(hour: hour, minute: minute, dayOffset: dayOffset, zoneQuery: zoneQuery)
    }

    /// Parse a single token like "3pm", "15:30", "3:30 pm", "9am", "9p.m.".
    private static func parseTimeToken(_ token: String) -> (Int, Int)? {
        var t = token.trimmingCharacters(in: .whitespaces)
        var meridiem: String? = nil
        // Detect am/pm suffix (incl. dotted forms).
        for suf in ["a.m.", "p.m.", "am", "pm", "a", "p"] {
            guard t.hasSuffix(suf) else { continue }
            // Bare "a"/"p" count as meridiem only after a digit or colon.
            var isMeridiem = true
            if suf == "a" || suf == "p" {
                let idx = t.index(t.endIndex, offsetBy: -1)
                let prev = t[t.index(before: idx)]
                isMeridiem = prev.isNumber || prev == ":"
            }
            if isMeridiem {
                meridiem = (suf.hasPrefix("a") || suf == "am" || suf == "a.m.") ? "am" : "pm"
                t = String(t.dropLast(suf.count))
                break
            }
        }
        t = t.trimmingCharacters(in: .whitespaces)

        var hour = 0, minute = 0
        let parts = t.split(separator: ":", omittingEmptySubsequences: false)
        guard let hStr = parts.first, let h = Int(hStr) else { return nil }
        if parts.count > 1 {
            guard let mi = Int(parts[1]) else { return nil }
            minute = mi
        }
        guard minute >= 0 && minute <= 59 else { return nil }

        if let meridiem = meridiem {
            guard h >= 1 && h <= 12 else { return nil }
            hour = h % 12
            if meridiem == "pm" { hour += 12 }
        } else {
            guard h >= 0 && h <= 23 else { return nil }
            hour = h
        }
        return (hour, minute)
    }
}
