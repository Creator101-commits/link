import Foundation
import Combine
import AppKit

/// Central state for the Clock menu-bar tool. Persists places and settings
/// under UserDefaults keys prefixed `clock.`. Keeps pure logic in ClockFormat /
/// ClockSolar / ClockTimeParser / ClockSearch for unit tests.
@MainActor
final class ClockModel: ObservableObject {
    static let shared = ClockModel()

    // MARK: - Settings

    struct Settings: Codable, Equatable {
        var timeFormat24 = false
        var showSeconds = false
        var dayDisplay: ClockFormat.DayDisplay = .relative
        var textSize: ClockFormat.TextSize = .standard
        var showSunriseSunset = true
        var scrollerEnabled = true
        var scrollerRange: ClockFormat.ScrollerRange = .oneDay
        var calendarEnabled = false
        var upcomingEvents = true
        var remindersEnabled = false
        var meetingAlertEnabled = true
        var nextMeetingInMenuBar = false
        var menuBarMode: ClockFormat.MenuBarMode = .standard
        var menuBarShowName = true
        var menuBarShowDay = false
        var menuBarShowDate = false
        /// Pinned = detached floating window instead of the popover.
        var pinned = false
        /// Global hotkey: Carbon keyCode + modifiers (0 = unset).
        var hotKeyCode = 0
        var hotKeyModifiers = 0
        var sortBy: SortBy = .manual

        enum SortBy: String, Codable, CaseIterable {
            case manual, name, label, offset
            var title: String {
                switch self {
                case .manual: return "Manual"
                case .name: return "Name"
                case .label: return "Label"
                case .offset: return "Time difference"
                }
            }
        }
    }

    // MARK: - Published state

    @Published var places: [ClockPlace] = [] {
        didSet { guard !isLoading else { return }; savePlaces(); rebuildVisiblePlaces() }
    }
    @Published var settings = Settings() {
        didSet { guard !isLoading else { return }; saveSettings(); rebuildVisiblePlaces() }
    }
    /// True while `loadAll` restores persisted state, so the @Published didSets
    /// don't re-save (and don't reach ClockStatusController/ClockCalendar) while
    /// `ClockModel.shared` is still inside its one-time init. Without this,
    /// `ClockStatusController.init`'s `model = ClockModel.shared` re-enters the
    /// same `dispatch_once` and traps on second launch.
    private var isLoading = false
    /// Scroller shift in seconds (0 = current time). Positive = forward.
    @Published var scrollerOffset: TimeInterval = 0 {
        didSet { rebuildVisiblePlaces() }
    }
    /// The instant rows display = now + scrollerOffset.
    @Published private(set) var displayNow = Date()
    /// Whether the Clock popover is currently visible (controls ticking).
    @Published var popoverVisible = false {
        didSet { rescheduleTicker() }
    }
    /// "Copied" toast state for row click.
    @Published var copiedToast = false
    /// Meeting-alert popup content (nil = hidden).
    @Published var meetingAlert: MeetingAlertInfo?

    struct MeetingAlertInfo: Equatable {
        var title: String
        var timeString: String
        var event: ClockCalendar.Event
    }

    private var ticker: Timer?
    private var observers: [NSObjectProtocol] = []

    /// Home first, then stored places (respecting manual order).
    var allPlaces: [ClockPlace] {
        [ClockHome.place] + places.sorted { $0.order < $1.order }
    }

    /// Master "Show Clock in menu bar" flag. Lives in its own UserDefaults key
    /// (not the settings blob) so Link's Settings page can toggle it without
    /// pulling in the clock stack; ClockStatusController observes the change.
    static var clockMenuBarEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "clock.showInMenuBar") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "clock.showInMenuBar") }
    }

    /// Places actually rendered (sorted per settings).
    @Published private(set) var visiblePlaces: [ClockPlace] = []

    /// Places flagged for the menu bar. Home's flag lives in `homeInMenuBar`
    /// because Home is derived, not stored.
    var menuBarPlaces: [ClockPlace] {
        var home = ClockHome.place
        home.showInMenuBar = homeInMenuBar
        var list = ([home] + places).filter { $0.showInMenuBar }
        list.sort { $0.order < $1.order }
        return list
    }

    private init() {
        loadAll()
        // Re-render Home when the system time zone changes.
        let obs = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSSystemTimeZoneDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.rebuildVisiblePlaces()
                self?.rescheduleTicker()
            }
        }
        observers.append(obs)
        displayNow = Date()
        rebuildVisiblePlaces()
    }

    // MARK: - Persistence

    private enum Keys {
        static let places = "clock.places"
        static let settings = "clock.settings"
        static let export = "clock.prefs"
    }

    private func loadAll() {
        isLoading = true
        defer { isLoading = false }
        let d = UserDefaults.standard
        if let data = d.data(forKey: Keys.places),
           let decoded = try? JSONDecoder().decode([ClockPlace].self, from: data) {
            places = decoded
        }
        if let data = d.data(forKey: Keys.settings),
           let s = try? JSONDecoder().decode(Settings.self, from: data) {
            settings = s
        }
        rebuildVisiblePlaces()
    }

    private func savePlaces() {
        if let data = try? JSONEncoder().encode(places) {
            UserDefaults.standard.set(data, forKey: Keys.places)
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Keys.settings)
        }
        // Live-toggle the status item and re-arm the meeting-alert timer.
        ClockStatusController.shared.applyVisibility()
        ClockCalendar.shared.rescheduleAlertTimer()
    }

    /// Codable envelope so places+settings serialize through JSONEncoder (not
    /// JSONSerialization, which cannot write Swift structs).
    private struct PreferencesPayload: Codable {
        var version: Int
        var places: [ClockPlace]
        var settings: Settings
    }

    /// Export places + settings as pretty JSON for sharing.
    func exportPreferences() -> String? {
        let payload = PreferencesPayload(version: 1, places: places, settings: settings)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(payload),
              let s = String(data: data, encoding: .utf8) else { return nil }
        return s
    }

    /// Import JSON produced by exportPreferences. Returns false on bad data.
    @discardableResult
    func importPreferences(_ json: String, replace: Bool = true) -> Bool {
        guard let data = json.data(using: .utf8),
              let payload = try? JSONDecoder().decode(PreferencesPayload.self, from: data) else { return false }
        if replace {
            places = payload.places
            settings = payload.settings
        } else {
            // Merge: append places not already present by id.
            let existing = Set(places.map(\.id))
            places = places + payload.places.filter { !existing.contains($0.id) }
        }
        return true
    }

    // MARK: - Places CRUD

    func addPlace(_ place: ClockPlace) {
        guard places.count < 50 else { return }
        // Avoid duplicate tz+name.
        if places.contains(where: { $0.timeZoneID == place.timeZoneID && $0.name == place.name }) { return }
        var p = place
        p.order = (places.map(\.order).max() ?? 0) + 1
        places.append(p)
    }

    func removePlace(_ place: ClockPlace) {
        places.removeAll { $0.id == place.id }
    }

    func renamePlace(_ place: ClockPlace, to label: String) {
        guard let idx = places.firstIndex(where: { $0.id == place.id }) else { return }
        places[idx].rename(label)
    }

    func toggleMenuBar(_ place: ClockPlace) {
        setMenuBar(place, on: !place.showInMenuBar)
    }

    /// Home's menu-bar visibility is tracked separately since Home isn't stored.
    var homeInMenuBar: Bool {
        get { UserDefaults.standard.bool(forKey: "clock.homeInMenuBar") }
        set { UserDefaults.standard.set(newValue, forKey: "clock.homeInMenuBar") }
    }

    func setMenuBar(_ place: ClockPlace, on: Bool) {
        if place.id == ClockHome.place.id {
            homeInMenuBar = on
            rebuildVisiblePlaces()
            return
        }
        guard let idx = places.firstIndex(where: { $0.id == place.id }) else { return }
        places[idx].showInMenuBar = on
    }

    /// Place id currently being drag-reordered (nil when not dragging).
    @Published var draggingPlaceID: String?

    /// Live reorder while dragging: move `draggedID` to sit immediately before
    /// `beforeTargetID` in the stored (manual) order. Switches sort to Manual on
    /// the first drag so the order the user sees is the order they set.
    func movePlaceLive(draggedID: String, beforeTargetID: String) {
        if settings.sortBy != .manual { settings.sortBy = .manual }
        guard let from = places.firstIndex(where: { $0.id == draggedID }) else { return }
        // Remove first so the target index isn't thrown off by the removal.
        let item = places.remove(at: from)
        guard let to = places.firstIndex(where: { $0.id == beforeTargetID }) else {
            places.insert(item, at: from) // target vanished; restore
            return
        }
        places.insert(item, at: to) // `to` is target's index post-removal => before it
        for (i, _) in places.enumerated() { places[i].order = i }
    }

    /// Move a place to the front of the manual order (drop onto the Home row).
    func movePlaceToFront(draggedID: String) {
        if settings.sortBy != .manual { settings.sortBy = .manual }
        guard let from = places.firstIndex(where: { $0.id == draggedID }), from != 0 else { return }
        let item = places.remove(at: from)
        places.insert(item, at: 0)
        for (i, _) in places.enumerated() { places[i].order = i }
    }

    func movePlace(from source: IndexSet, to destination: Int) {
        places.move(fromOffsets: source, toOffset: destination)
        // Reassign order to keep drag order stable.
        for (i, _) in places.enumerated() { places[i].order = i }
    }

    // MARK: - Sorting

    func rebuildVisiblePlaces() {
        var list = allPlaces
        switch settings.sortBy {
        case .manual:
            list = ([ClockHome.place]) + places.sorted { $0.order < $1.order }
        case .name:
            list = ([ClockHome.place]) + places.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .label:
            list = ([ClockHome.place]) + places.sorted { $0.displayLabel.localizedCaseInsensitiveCompare($1.displayLabel) == .orderedAscending }
        case .offset:
            list = ([ClockHome.place]) + places.sorted {
                let a = $0.timeZone.secondsFromGMT(for: displayNow)
                let b = $1.timeZone.secondsFromGMT(for: displayNow)
                return a > b // "ahead" first
            }
        }
        visiblePlaces = list
    }

    // MARK: - Scroller

    var scrollerHalfSpan: TimeInterval { settings.scrollerRange.halfSpanSeconds }

    /// Clamp the scroller offset into [-halfSpan, +halfSpan].
    func setScroller(_ value: TimeInterval) {
        scrollerOffset = max(-scrollerHalfSpan, min(scrollerHalfSpan, value))
    }

    func resetScroller() { setScroller(0) }

    /// Nudge the scroller by a delta (arrow keys = 15 min).
    func nudgeScroller(_ delta: TimeInterval) { setScroller(scrollerOffset + delta) }

    // MARK: - Type-a-time

    /// Resolve a parsed time to an absolute Date in the chosen zone, then set
    /// the scroller so `displayNow` equals that instant.
    /// Returns an error string matching Clocker's wording on failure.
    func applyTypedTime(_ parsed: ClockTimeParser.Parsed) -> String? {
        // Resolve target zone: explicit "in <query>" else Home.
        let tz: TimeZone
        if let q = parsed.zoneQuery, !q.isEmpty {
            guard let found = resolveZone(query: q) else {
                return "Invalid time"
            }
            tz = found
        } else {
            tz = TimeZone.current
        }
        var cal = Calendar.current
        cal.timeZone = tz
        var comps = cal.dateComponents([.year, .month, .day], from: Date())
        comps.day = (comps.day ?? 1) + parsed.dayOffset
        comps.hour = parsed.hour
        comps.minute = parsed.minute
        comps.second = 0
        guard let targetLocal = cal.date(from: comps) else { return "Invalid time" }

        // Scroller offset needed so that now+offset == target instant.
        let offset = targetLocal.timeIntervalSinceNow
        if abs(offset) > scrollerHalfSpan {
            return "That time is past the end of the time scroller"
        }
        setScroller(offset)
        return nil
    }

    /// Resolve "in <query>" to a time zone using places then the city index.
    func resolveZone(query: String) -> TimeZone? {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        // Match against existing place labels/names first.
        for p in allPlaces {
            if p.displayLabel.lowercased() == q || p.name.lowercased() == q {
                return p.timeZone
            }
        }
        // Then the city index.
        ClockCityIndex.shared.load()
        if let hit = ClockSearch.search(q, cities: ClockCityIndex.shared.records, limit: 1).first {
            return TimeZone(identifier: hit.timeZoneID)
        }
        // Finally raw tz identifiers / abbreviations.
        if let tz = TimeZone(identifier: q) { return tz }
        if let abbr = ClockSearch.abbreviations[q], let tz = TimeZone(identifier: abbr) { return tz }
        return nil
    }

    // MARK: - Ticker

    /// The model ticker runs ONLY while the popover/pin is open, ticking once per
    /// second (aligned to the next whole second) so rows and seconds stay live.
    /// While closed there is no model timer at all: the menu-bar text is driven
    /// by ClockStatusController's single minute-aligned timer instead.
    func rescheduleTicker() {
        ticker?.invalidate()
        ticker = nil
        guard popoverVisible else {
            displayNow = Date().addingTimeInterval(scrollerOffset)
            return
        }
        let fire = ClockFormat.nextSecondStart()
        let t = Timer(fire: fire, interval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        t.tolerance = ClockFormat.timerTolerance(interval: 1.0)
        RunLoop.main.add(t, forMode: .common)
        ticker = t
        tick()
    }

    /// Refresh the displayed instant. Called by the ticker and on open.
    func tick() {
        displayNow = Date().addingTimeInterval(scrollerOffset)
    }

    /// Call when popover visibility changes (from the controller / view).
    func setPopoverVisible(_ v: Bool) {
        popoverVisible = v
        if v { tick() }
    }

    func showCopiedToast() {
        copiedToast = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            copiedToast = false
        }
    }

    // MARK: - Row copy

    /// "Label: 3:41 PM, Tue" for click-to-copy.
    func copyString(for place: ClockPlace) -> String {
        let d = displayNow
        let time = ClockFormat.timeString(date: d, timeZone: place.timeZone,
                                          use24Hour: settings.timeFormat24,
                                          showSeconds: settings.showSeconds)
        var cal = Calendar.current; cal.timeZone = place.timeZone
        let wd = cal.component(.weekday, from: d)
        let day = Self.weekdayShort(wd)
        return "\(place.displayLabel): \(time), \(day)"
    }

    static func weekdayShort(_ wd: Int) -> String {
        let names = ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return names[wd]
    }

    // MARK: - Menu bar text

    /// Text shown in the Clock status item (standard mode), or nil to show the
    /// `clock` symbol. Includes the next-meeting title when enabled.
    func menuBarTitle(now: Date = Date()) -> String? {
        guard Self.clockMenuBarEnabled else { return nil }
        let shown = menuBarPlaces
        var title = ""
        if !shown.isEmpty {
            let entries = shown.map { p -> (label: String, date: Date, tz: TimeZone) in
                (p.displayLabel, now.addingTimeInterval(scrollerOffset), p.timeZone)
            }
            title = ClockFormat.menuBarStandard(
                places: entries, reference: TimeZone.current,
                use24Hour: settings.timeFormat24, showSeconds: settings.showSeconds && settings.menuBarMode == .standard,
                showName: settings.menuBarShowName, showDay: settings.menuBarShowDay,
                showDate: settings.menuBarShowDate
            )
        }
        if settings.nextMeetingInMenuBar, let m = ClockCalendar.shared.nextMeetingTitle(now: now) {
            title = title.isEmpty ? m : "\(m) · \(title)"
        }
        if title.isEmpty { return nil }
        return title
    }

    /// Whether the menu bar should show the `clock` symbol (no places favourited).
    var showsClockSymbol: Bool {
        Self.clockMenuBarEnabled && menuBarPlaces.isEmpty &&
            !(settings.nextMeetingInMenuBar && ClockCalendar.shared.nextMeetingTitle() != nil)
    }
}
