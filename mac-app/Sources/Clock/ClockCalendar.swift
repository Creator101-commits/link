import Foundation
import EventKit
import AppKit

/// EventKit-backed calendar + reminders for the Clock tool. Fully local; reads
/// whatever calendars the Mac already has. Access is requested lazily, only
/// when a calendar/reminder feature is switched on.
@MainActor
final class ClockCalendar: ObservableObject {
    static let shared = ClockCalendar()

    private let store = EKEventStore()

    /// Snapshot/test override: when set, EventKit is bypassed entirely.
    var snapshotEvents: [Event]? = nil
    var snapshotReminders: [Reminder]? = nil

    @Published var authorizationStatus: EKAuthorizationStatus = .notDetermined
    @Published var reminderStatus: EKAuthorizationStatus = .notDetermined
    @Published var calendars: [EKCalendar] = []
    @Published var events: [Event] = []
    @Published var reminders: [Reminder] = []
    @Published var selectedDay: Date = Date()
    /// Day the month grid is showing.
    @Published var visibleMonth: Date = Date()

    /// A calendar event normalized for the UI (works for real + snapshot events).
    struct Event: Identifiable, Equatable {
        var id: String
        var title: String
        var start: Date
        var end: Date
        var isAllDay: Bool
        var calendarTitle: String
        var joinURL: URL?
        var eventIdentifier: String?   // for "Open in Calendar"
        var calendarItemID: String?    // EKCalendarItem calendarItemIdentifier
        var writableCalendarID: String?
    }

    struct Reminder: Identifiable, Equatable {
        var id: String
        var title: String
        var due: Date
        var timeZoneID: String?
        var completed: Bool
    }

    /// Join-link provider detected in an event.
    enum JoinProvider: String {
        case zoom, meet, teams, webex, facetime, generic
        var title: String {
            switch self {
            case .zoom: return "Zoom"
            case .meet: return "Google Meet"
            case .teams: return "Microsoft Teams"
            case .webex: return "Webex"
            case .facetime: return "FaceTime"
            case .generic: return "Join"
            }
        }
    }

    private init() {
        refreshAuthorization()
        // Reload + re-arm the meeting-alert timer when calendar data changes.
        NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.loadEvents()
                self?.rescheduleAlertTimer()
            }
        }
    }

    /// macOS 14 reports `.fullAccess`; earlier versions report `.authorized`.
    private func granted(_ s: EKAuthorizationStatus) -> Bool {
        if #available(macOS 14.0, *) {
            return s == .fullAccess || s == .authorized
        }
        return s == .authorized
    }

    // MARK: - Authorization

    func refreshAuthorization() {
        authorizationStatus = EKEventStore.authorizationStatus(for: .event)
        reminderStatus = EKEventStore.authorizationStatus(for: .reminder)
        if granted(authorizationStatus) {
            loadCalendars()
        }
    }

    /// Request calendar access (full on macOS 14+, write-only older).
    /// Returns true when events can be read.
    func requestCalendarAccess() async -> Bool {
        if #available(macOS 14.0, *) {
            do {
                let ok = try await store.requestFullAccessToEvents()
                await MainActor.run { self.refreshAuthorization(); self.loadEvents() }
                return ok
            } catch {
                return false
            }
        } else {
            return await withCheckedContinuation { cont in
                store.requestAccess(to: .event) { ok, _ in
                    Task { @MainActor in
                        self.refreshAuthorization(); self.loadEvents()
                        cont.resume(returning: ok)
                    }
                }
            }
        }
    }

    func requestReminderAccess() async -> Bool {
        if #available(macOS 14.0, *) {
            do {
                let ok = try await store.requestFullAccessToReminders()
                await MainActor.run { self.refreshAuthorization(); self.loadReminders() }
                return ok
            } catch { return false }
        } else {
            return await withCheckedContinuation { cont in
                store.requestAccess(to: .reminder) { ok, _ in
                    Task { @MainActor in
                        self.refreshAuthorization(); self.loadReminders()
                        cont.resume(returning: ok)
                    }
                }
            }
        }
    }

    var canReadEvents: Bool { granted(authorizationStatus) }
    var canReadReminders: Bool { granted(reminderStatus) }
    var remindersDenied: Bool {
        reminderStatus == .denied || reminderStatus == .restricted
    }

    // MARK: - Loading

    func loadCalendars() {
        calendars = store.calendars(for: .event).sorted { $0.title < $1.title }
    }

    /// Load events for a window around `around` (default: -7d...+60d).
    func loadEvents(around date: Date = Date()) {
        if let snap = snapshotEvents { events = snap; return }
        guard canReadEvents else { events = []; return }
        let start = Calendar.current.date(byAdding: .day, value: -7, to: date) ?? date
        let end = Calendar.current.date(byAdding: .day, value: 60, to: date) ?? date
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let eks = store.events(matching: pred)
        events = eks.map(Self.mapEvent)
        rescheduleAlertTimer()
    }

    func loadReminders() {
        if let snap = snapshotReminders { reminders = snap; return }
        guard canReadReminders else { reminders = []; return }
        let pred = store.predicateForReminders(in: nil)
        store.fetchReminders(matching: pred) { eks in
            let mapped = (eks ?? []).compactMap { ek -> Reminder? in
                guard let due = ek.dueDateComponents, let title = ek.title else { return nil }
                var cal = Calendar.current
                cal.timeZone = TimeZone(identifier: due.timeZone?.identifier ?? "") ?? .current
                let comps = DateComponents(year: due.year, month: due.month, day: due.day,
                                           hour: due.hour, minute: due.minute)
                guard let d = cal.date(from: comps) else { return nil }
                return Reminder(id: ek.calendarItemIdentifier, title: title,
                                due: d, timeZoneID: due.timeZone?.identifier,
                                completed: ek.isCompleted)
            }.sorted { $0.due < $1.due }
            Task { @MainActor in self.reminders = mapped }
        }
    }

    static func mapEvent(_ ek: EKEvent) -> Event {
        let text = ([ek.url?.absoluteString].compactMap { $0 } +
                    [ek.location].compactMap { $0 } +
                    [ek.notes].compactMap { $0 }).joined(separator: " ")
        return Event(
            id: ek.eventIdentifier ?? UUID().uuidString,
            title: ek.title ?? "(No title)",
            start: ek.startDate, end: ek.endDate,
            isAllDay: ek.isAllDay,
            calendarTitle: ek.calendar?.title ?? "",
            joinURL: detectJoinURL(in: text),
            eventIdentifier: ek.eventIdentifier,
            calendarItemID: ek.calendarItemIdentifier,
            writableCalendarID: ek.calendar?.allowsContentModifications == true ? ek.calendar?.calendarIdentifier : nil
        )
    }

    // MARK: - Join link detection

    /// Detect Zoom / Google Meet / Teams / Webex / FaceTime links in free text.
    /// Returns the best URL found (prefers explicit meeting providers).
    static func detectJoinURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let matches = detector.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text))
        var generic: URL?
        for m in matches {
            guard let r = Range(m.range, in: text), let url = URL(string: String(text[r])) else { continue }
            let host = (url.host ?? "").lowercased()
            let s = url.absoluteString.lowercased()
            if host.contains("zoom.us") || s.contains("zoom.us") { return url }
            if host.contains("meet.google") || s.contains("meet.google") { return url }
            if host.contains("teams.microsoft") || host.contains("teams.live") || s.contains("teams.microsoft") { return url }
            if host.contains("webex") || s.contains("webex") { return url }
            if host.contains("facetime") || s.hasPrefix("facetime:") { return url }
            if generic == nil { generic = url }
        }
        return generic
    }

    static func provider(for url: URL) -> JoinProvider {
        let s = url.absoluteString.lowercased()
        if s.contains("zoom.us") { return .zoom }
        if s.contains("meet.google") { return .meet }
        if s.contains("teams.microsoft") || s.contains("teams.live") { return .teams }
        if s.contains("webex") { return .webex }
        if s.contains("facetime") || s.hasPrefix("facetime:") { return .facetime }
        return .generic
    }

    // MARK: - Queries for the UI

    /// Events on a given local day (in the device's calendar).
    func events(on day: Date) -> [Event] {
        var cal = Calendar.current
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start
        return events.filter { $0.start >= start && $0.start < end }
            .sorted { $0.start < $1.start }
    }

    /// Incomplete reminders due on a given local day, sorted by due time.
    func reminders(on day: Date) -> [Reminder] {
        var cal = Calendar.current
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start
        return reminders.filter { !$0.completed && $0.due >= start && $0.due < end }
            .sorted { $0.due < $1.due }
    }

    /// Upcoming events today + tomorrow, capped, plus overflow count.
    func upcoming(now: Date = Date(), limit: Int = 6) -> (items: [Event], more: Int) {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: now)
        let tomorrowEnd = cal.date(byAdding: .day, value: 2, to: todayStart) ?? now
        let upcoming = events.filter { !$0.isAllDay && $0.end > now && $0.start < tomorrowEnd }
            .sorted { $0.start < $1.start }
        return (Array(upcoming.prefix(limit)), max(0, upcoming.count - limit))
    }

    /// Next meeting starting within `window` seconds (default 30 min), excluding
    /// all-day events. Returns title + start for the menu bar.
    func nextMeetingTitle(now: Date = Date(), window: TimeInterval = 30 * 60) -> String? {
        let upcoming = events.filter {
            !$0.isAllDay && $0.start >= now && $0.start.timeIntervalSince(now) <= window
        }.sorted { $0.start < $1.start }
        return upcoming.first?.title
    }

    /// Next event start (any, incl. all-day excluded) for alert scheduling.
    func nextAlertCandidate(now: Date = Date()) -> Event? {
        events.filter { !$0.isAllDay && $0.start > now }
            .sorted { $0.start < $1.start }
            .first
    }

    /// Next event that hasn't been alerted yet (for scheduling the alert timer).
    private func nextUnalertedEvent(now: Date = Date()) -> Event? {
        events.filter {
            !$0.isAllDay && $0.start > now && !alertedIDs.contains($0.id)
        }.sorted { $0.start < $1.start }.first
    }

    // MARK: - Alerts (1 minute before)

    private var alertTimer: Timer?
    private var alertedIDs = Set<String>()

    /// (Re)arm a single one-shot timer for the next event's 1-minute-before
    /// alert. Called on event reload, wake/clock/time-zone change, after each
    /// alert fires, and when the meeting-alert setting toggles.
    func rescheduleAlertTimer() {
        alertTimer?.invalidate()
        alertTimer = nil
        guard ClockModel.shared.settings.meetingAlertEnabled else { return }
        guard canReadEvents || snapshotEvents != nil else { return }
        guard let ev = nextUnalertedEvent() else { return }

        // Fire at start - 60s; if that moment already passed but the meeting
        // hasn't started, fire almost immediately so the user still gets it.
        let alertAt = ev.start.addingTimeInterval(-60)
        let fireAt = max(alertAt, Date().addingTimeInterval(0.2))
        let id = ev.id
        let t = Timer(fire: fireAt, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.fireAlert(forID: id) }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        alertTimer = t
    }

    /// The alert timer fired: surface the panel under the Clock status item,
    /// auto-hide after 8 s, then re-arm for the next event.
    private func fireAlert(forID id: String) {
        defer { rescheduleAlertTimer() }
        guard ClockModel.shared.settings.meetingAlertEnabled,
              let ev = events.first(where: { $0.id == id }),
              !alertedIDs.contains(id) else { return }
        // Only alert inside the window (not long past start, not far future).
        let untilStart = ev.start.timeIntervalSinceNow
        guard untilStart <= 90, untilStart > -30 else { return }
        alertedIDs.insert(id)

        let timeStr = ClockFormat.timeString(date: ev.start, timeZone: .current,
                                             use24Hour: ClockModel.shared.settings.timeFormat24,
                                             showSeconds: false)
        ClockModel.shared.meetingAlert = ClockModel.MeetingAlertInfo(
            title: ev.title, timeString: timeStr, event: ev
        )
        ClockStatusController.shared.syncMeetingAlert()
        // Auto-hide after 8 s if not dismissed.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if ClockModel.shared.meetingAlert?.event.id == id {
                ClockModel.shared.meetingAlert = nil
                ClockStatusController.shared.syncMeetingAlert()
            }
        }
    }

    func dismissAlert() {
        ClockModel.shared.meetingAlert = nil
        ClockStatusController.shared.syncMeetingAlert()
    }

    func joinAlertEvent() {
        guard let alert = ClockModel.shared.meetingAlert, let url = alert.event.joinURL else { return }
        NSWorkspace.shared.open(url)
        dismissAlert()
    }

    // MARK: - New event

    /// Create a calendar event. Returns nil on success, else an error message.
    @discardableResult
    func createEvent(title: String, start: Date, end: Date,
                     calendarID: String?, alertMinutes: Int?) async -> String? {
        guard canReadEvents else { return "Calendar access is off." }
        let ek = EKEvent(eventStore: store)
        ek.title = title.isEmpty ? "New Event" : title
        ek.startDate = start
        ek.endDate = end
        ek.calendar = store.calendars(for: .event).first { $0.calendarIdentifier == calendarID }
            ?? store.defaultCalendarForNewEvents
        if ek.calendar == nil { return "No writable calendar." }
        if let mins = alertMinutes, mins > 0 {
            ek.addAlarm(EKAlarm(relativeOffset: -Double(mins) * 60))
        }
        do {
            try store.save(ek, span: .thisEvent, commit: true)
            loadEvents()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Open an event in Calendar.app via its calendarItemIdentifier.
    func openInCalendar(_ event: Event) {
        guard let id = event.calendarItemID else {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
            return
        }
        // ical:// scheme deep-links to the event.
        if let url = URL(string: "ical://ekevent/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)") {
            if NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
                NSWorkspace.shared.open(url)
                return
            }
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
    }

    // MARK: - Reminders

    /// Create a reminder due at `due` in `timeZone` (defaults to Home).
    @discardableResult
    func createReminder(title: String, due: Date, timeZone: TimeZone?) async -> String? {
        guard canReadReminders else { return "Reminders access is off." }
        let ek = EKReminder(eventStore: store)
        ek.title = title.isEmpty ? "Reminder" : title
        var cal = Calendar.current
        if let tz = timeZone { cal.timeZone = tz }
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: due)
        ek.dueDateComponents = comps
        ek.calendar = store.defaultCalendarForNewReminders() ?? store.calendars(for: .reminder).first
        guard ek.calendar != nil else { return "No reminders calendar." }
        do {
            try store.save(ek, commit: true)
            loadReminders()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
