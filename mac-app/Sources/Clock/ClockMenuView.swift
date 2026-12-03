import SwiftUI
import Carbon
import AppKit

/// The Clock popover content: places list, time scroller, type-a-time,
/// calendar/events, and settings. Width is fixed at 360 by the controller.
struct ClockMenuView: View {
    /// Snapshot-harness hooks: render deterministic state without EventKit
    /// prompts or key monitors. Not used by the app.
    static var snapshotMode = false
    static var snapshotShowSettings = false
    static var snapshotShowAddPlace = false

    /// In-popover pages. Everything renders inline (no .sheet) so the
    /// transient NSPopover never closes when the user interacts with the
    /// calendar, forms, or search.
    private enum ClockPage {
        case main, settings, addPlace, newEvent, newReminder
    }

    @ObservedObject private var model = ClockModel.shared
    @ObservedObject private var cal = ClockCalendar.shared
    @State private var page: ClockPage = .main
    @State private var typedTime = ""
    @State private var typedError: String?
    @State private var searchQuery = ""
    @State private var searchResults: [ClockSearchResult] = []
    @State private var scrollerKeyMonitor: Any?
    /// Measured height of the main scroll content.
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Color.bridgeSeparator)
            pageContent
            Divider().overlay(Color.bridgeSeparator)
            footer
        }
        .frame(width: 360)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            model.setPopoverVisible(true)
            if Self.snapshotShowSettings { page = .settings }
            if Self.snapshotShowAddPlace {
                page = .addPlace
                searchQuery = "lon"
            }
            if !Self.snapshotMode {
                installScrollerKeys()
                if model.settings.calendarEnabled {
                    ensureCalendarAccess()
                }
            }
        }
        .onDisappear {
            model.setPopoverVisible(false)
            if let m = scrollerKeyMonitor {
                NSEvent.removeMonitor(m)
                scrollerKeyMonitor = nil
            }
            ClockCityIndex.shared.unload()
        }
    }

    // MARK: - Page content

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .main:
            mainContent
        case .settings:
            ScrollView {
                settingsPage
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
        case .addPlace:
            addPlaceContent
        case .newEvent:
            formScroll { NewEventForm(onClose: { page = .main }) }
        case .newReminder:
            formScroll { ReminderForm(onClose: { page = .main }) }
        }
    }

    /// Scroll wrapper for the inline forms (New Event / New Reminder), padded
    /// like the rest of the popover content.
    @ViewBuilder
    private func formScroll<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            content()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
    }

    /// The main page. When the calendar is enabled it stays pinned at the top
    /// (header + month grid) and never scrolls away; the rest scrolls in a
    /// fixed-height area so the popover keeps a stable size.
    @ViewBuilder
    private var mainContent: some View {
        let calOn = model.settings.calendarEnabled
        VStack(spacing: 0) {
            if calOn {
                calendarPinned
            }
            ScrollView {
                mainScrollContent(calOn: calOn)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: ClockContentHeightKey.self, value: g.size.height)
                    })
            }
            .frame(height: scrollFrameHeight(calOn: calOn))
            .onPreferenceChange(ClockContentHeightKey.self) { contentHeight = $0 }
        }
    }

    /// Shrinks to the content and caps at what fits on screen, so a short
    /// list leaves no empty gap and a long one scrolls. nil in snapshot mode
    /// so the PNG renders full content.
    private func scrollFrameHeight(calOn: Bool) -> CGFloat? {
        if Self.snapshotMode { return nil }
        let visibleH = NSScreen.main?.visibleFrame.height ?? 900
        let cap = min(max(visibleH - 160 - (calOn ? 300 : 0), 160), 560)
        return contentHeight > 0 ? min(contentHeight, cap) : cap
    }

    /// Ordered scroll content for the main page.
    @ViewBuilder
    private func mainScrollContent(calOn: Bool) -> some View {
        VStack(spacing: 10) {
            if calOn {
                if showDaySection { dayEventsSection }
                if model.settings.upcomingEvents && cal.canReadEvents { upcomingSection }
                placesSection
                scrollerSection
                typedTimeSection
            } else {
                placesSection
                scrollerSection
                typedTimeSection
                if model.settings.upcomingEvents && cal.canReadEvents { upcomingSection }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            if page != .main {
                Button { page = .main } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            Label(headerTitle, systemImage: headerIcon)
                .font(.headline)
            Spacer()
            if page == .main && model.scrollerOffset != 0 {
                Button("Back to now") { model.resetScroller() }
                    .font(.caption)
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var headerTitle: String {
        switch page {
        case .main: return "Clock"
        case .settings: return "Settings"
        case .addPlace: return "Add place"
        case .newEvent: return "New Event"
        case .newReminder: return "New Reminder"
        }
    }

    private var headerIcon: String {
        switch page {
        case .main: return "clock"
        case .settings: return "gearshape"
        case .addPlace: return "plus.magnifyingglass"
        case .newEvent: return "calendar.badge.plus"
        case .newReminder: return "bell.badge"
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            footerButton(title: "Settings", systemName: "gearshape",
                         active: page == .settings) {
                page = (page == .settings) ? .main : .settings
            }
            .opacity(page == .settings ? 0.6 : 1)
            footerButton(title: "Quit", systemName: "power") {
                NSApp.terminate(nil)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func footerButton(title: String, systemName: String,
                              active: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemName)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .bridgeGlass(radius: 8)
    }

    // MARK: - Add place (inline)

    /// The add-place search, shown in place of the main content with a back
    /// chevron in the header (same pattern as Settings).
    private var addPlaceContent: some View {
        AddPlaceSheet(query: $searchQuery, results: $searchResults) { result in
            model.addPlace(result.toPlace(order: model.places.count))
            page = .main
            searchQuery = ""
            searchResults = []
        }
    }

    // MARK: - Places

    private var placesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionHeader(title: "PLACES")
                Spacer()
                Menu {
                    ForEach(ClockModel.Settings.SortBy.allCases, id: \.self) { s in
                        Button {
                            model.settings.sortBy = s
                        } label: {
                            if model.settings.sortBy == s {
                                Label(s.title, systemImage: "checkmark")
                            } else { Text(s.title) }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 22)
                Button { page = .addPlace } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            if model.visiblePlaces.isEmpty {
                Text("Add your first place")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                ForEach(model.visiblePlaces) { place in
                    PlaceRow(place: place)
                        .onDrag {
                            // Home is pinned first and can't be dragged.
                            if place.id != ClockHome.place.id {
                                model.draggingPlaceID = place.id
                            }
                            return NSItemProvider(object: place.id as NSString)
                        }
                        .onDrop(of: [.text], delegate: PlaceRowDropDelegate(model: model, target: place))
                }
            }
        }
    }

    // MARK: - Scroller

    @ViewBuilder
    private var scrollerSection: some View {
        if model.settings.scrollerEnabled {
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader(title: "TIME SCROLLER")
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.caption).foregroundStyle(.secondary)
                    Slider(value: Binding(
                        get: { model.scrollerOffset },
                        set: { model.setScroller($0) }
                    ), in: -model.scrollerHalfSpan...model.scrollerHalfSpan)
                    Button { model.nudgeScroller(-900) } label: {
                        Image(systemName: "chevron.left").font(.caption2)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    Button { model.nudgeScroller(900) } label: {
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    Text(scrollerLabel)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(model.scrollerOffset == 0 ? .secondary : Color.accentColor)
                        .frame(minWidth: 64, alignment: .trailing)
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var scrollerLabel: String {
        let s = model.scrollerOffset
        if s == 0 { return "now" }
        let sign = s > 0 ? "+" : "-"
        let a = abs(s)
        let h = Int(a) / 3600
        let m = (Int(a) % 3600) / 60
        if h > 0 && m > 0 { return "\(sign)\(h)h \(m)m" }
        if h > 0 { return "\(sign)\(h)h" }
        return "\(sign)\(m)m"
    }

    // MARK: - Type a time

    private var typedTimeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "TYPE A TIME")
            HStack(spacing: 8) {
                TextField("3pm, 15:30, 9am tomorrow, in Tokyo", text: $typedTime)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                    .onSubmit { submitTypedTime() }
                Button("Set") { submitTypedTime() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(typedTime.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let err = typedError {
                Text(err).font(.caption).foregroundStyle(.red)
            } else {
                Text("Shifts every clock to that moment.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    private func submitTypedTime() {
        guard let parsed = ClockTimeParser.parse(typedTime) else {
            typedError = "Invalid time"
            return
        }
        if let err = model.applyTypedTime(parsed) {
            typedError = err
        } else {
            typedError = nil
            typedTime = ""
        }
    }

    // MARK: - Calendar

    /// The pinned calendar header + month grid (or the access card). Lives
    /// outside the ScrollView so it never scrolls away while the user picks a
    /// day. Only mutates ClockCalendar state — nothing here activates another
    /// app or window, so the transient popover stays open.
    private var calendarPinned: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionHeader(title: "CALENDAR")
                Spacer()
                Menu {
                    Button { page = .newEvent } label: {
                        Label("New Event", systemImage: "calendar.badge.plus")
                    }
                    Button { page = .newReminder } label: {
                        Label("New Reminder", systemImage: "bell.badge.plus")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 22)
                .focusable(false)
            }

            if !cal.canReadEvents {
                LinkCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(cal.authorizationStatus == .denied || cal.authorizationStatus == .restricted
                             ? "Calendar access is off. Enable it in System Settings > Privacy & Security > Calendars."
                             : "Link needs calendar access to show events.")
                            .font(.caption).foregroundStyle(.secondary)
                        if cal.authorizationStatus == .notDetermined {
                            Button("Allow Access") { ensureCalendarAccess() }
                                .controlSize(.small)
                        }
                    }
                }
            } else {
                LinkCard { MonthGrid() }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    /// Whether the selected-day events card has anything to show.
    private var showDaySection: Bool {
        cal.canReadEvents || (model.settings.remindersEnabled && cal.canReadReminders)
    }

    /// Header for the selected-day card: "Today"/"Tomorrow"/"Yesterday" or a
    /// "Wed, Dec 3"-style date. SectionHeader uppercases it.
    private var dayHeaderTitle: String {
        let day = cal.selectedDay
        let gcal = Calendar.current
        if gcal.isDateInToday(day) { return "Today" }
        if gcal.isDateInTomorrow(day) { return "Tomorrow" }
        if gcal.isDateInYesterday(day) { return "Yesterday" }
        let f = DateFormatter(); f.dateFormat = "EEE, MMM d"
        return f.string(from: day)
    }

    /// The selected day's events + reminders card, inside the scroll area.
    private var dayEventsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: dayHeaderTitle)
            LinkCard { dayEventsList }
        }
    }

    private var dayEventsList: some View {
        let dayEvents = cal.events(on: cal.selectedDay)
        let dayReminders = model.settings.remindersEnabled && cal.canReadReminders
            ? cal.reminders(on: cal.selectedDay) : []
        return VStack(spacing: 0) {
            if dayEvents.isEmpty && dayReminders.isEmpty {
                Text("No events").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(Array(dayEvents.prefix(4).enumerated()), id: \.element.id) { i, ev in
                    if i > 0 { cardDivider() }
                    EventRow(event: ev)
                }
                ForEach(Array(dayReminders.prefix(4).enumerated()), id: \.element.id) { i, rem in
                    if i > 0 || !dayEvents.isEmpty { cardDivider() }
                    ReminderRow(reminder: rem)
                }
            }
        }
    }

    private var upcomingSection: some View {
        let up = cal.upcoming()
        return VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "UPCOMING")
            LinkCard {
                VStack(spacing: 0) {
                    if up.items.isEmpty {
                        Text("No events today or tomorrow.")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(Array(up.items.enumerated()), id: \.element.id) { i, ev in
                            if i > 0 { cardDivider() }
                            EventRow(event: ev, compact: true)
                        }
                        if up.more > 0 {
                            cardDivider()
                            Text("+\(up.more) more").font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
    }

    /// Request calendar/reminder access only while the status is still
    /// undecided — a granted/denied status never re-prompts. The system
    /// permission dialog steals key focus and closes the transient popover,
    /// so after a grant we ask the controller to re-show it.
    private func ensureCalendarAccess() {
        if cal.authorizationStatus == .notDetermined {
            Task {
                let ok = await cal.requestCalendarAccess()
                if ok { ClockStatusController.shared.reopenIfNeeded() }
            }
        }
        if model.settings.remindersEnabled && cal.reminderStatus == .notDetermined {
            Task {
                let ok = await cal.requestReminderAccess()
                if ok { ClockStatusController.shared.reopenIfNeeded() }
            }
        }
    }

    // MARK: - Settings page

    private var settingsPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsSection("Time") {
                LinkCard {
                    VStack(spacing: 10) {
                        clockToggleRow("24-hour time",
                                       subtitle: "Show times like 15:30 instead of 3:30 PM",
                                       isOn: $model.settings.timeFormat24)
                        cardDivider()
                        clockToggleRow("Show seconds",
                                       subtitle: "Append seconds to each place's time",
                                       isOn: $model.settings.showSeconds)
                        cardDivider()
                        clockPickerRow("Day display", selection: $model.settings.dayDisplay,
                                       options: ClockFormat.DayDisplay.allCases.map { ($0, $0.title) })
                        cardDivider()
                        clockPickerRow("Text size", selection: $model.settings.textSize,
                                       options: ClockFormat.TextSize.allCases.map { ($0, $0.title) })
                    }
                }
            }
            settingsSection("Clocks") {
                LinkCard {
                    VStack(spacing: 10) {
                        clockToggleRow("Sunrise and sunset",
                                       subtitle: "Show solar times for places with coordinates",
                                       isOn: $model.settings.showSunriseSunset)
                        cardDivider()
                        clockToggleRow("Time scroller",
                                       subtitle: "Slide every clock to a different moment",
                                       isOn: $model.settings.scrollerEnabled)
                        if model.settings.scrollerEnabled {
                            cardDivider()
                            clockPickerRow("Scroller range", selection: $model.settings.scrollerRange,
                                           options: ClockFormat.ScrollerRange.allCases.map { ($0, $0.title) })
                        }
                    }
                }
            }
            settingsSection("Calendar & events") {
                LinkCard {
                    VStack(spacing: 10) {
                        clockToggleRow("Calendar",
                                       subtitle: "Show a month calendar and events",
                                       isOn: $model.settings.calendarEnabled)
                        cardDivider()
                        clockToggleRow("Upcoming events",
                                       subtitle: "List today and tomorrow's events",
                                       isOn: $model.settings.upcomingEvents)
                        cardDivider()
                        clockToggleRow("Reminders",
                                       subtitle: "Show due reminders and set them per place",
                                       isOn: $model.settings.remindersEnabled)
                        cardDivider()
                        clockToggleRow("Meeting alert popup",
                                       subtitle: "Warn one minute before a meeting",
                                       isOn: $model.settings.meetingAlertEnabled)
                        cardDivider()
                        clockToggleRow("Next meeting in menu bar",
                                       subtitle: "Show the next meeting title near the clock",
                                       isOn: $model.settings.nextMeetingInMenuBar)
                    }
                }
            }
            settingsSection("Menu bar") {
                LinkCard {
                    VStack(spacing: 10) {
                        clockPickerRow("Mode", selection: $model.settings.menuBarMode,
                                       options: ClockFormat.MenuBarMode.allCases.map { ($0, $0.title) })
                        cardDivider()
                        clockToggleRow("Show place name",
                                       subtitle: "Include the place label in menu bar text",
                                       isOn: $model.settings.menuBarShowName)
                        cardDivider()
                        clockToggleRow("Show day",
                                       subtitle: "Include the weekday in menu bar text",
                                       isOn: $model.settings.menuBarShowDay)
                        cardDivider()
                        clockToggleRow("Show date",
                                       subtitle: "Include the date in menu bar text",
                                       isOn: $model.settings.menuBarShowDate)
                    }
                }
            }
            settingsSection("General") {
                LinkCard {
                    VStack(spacing: 10) {
                        clockShortcutRow()
                        cardDivider()
                        clockToggleRow("Pin panel to a floating window",
                                       subtitle: "Keep the clock panel open as a separate window",
                                       isOn: $model.settings.pinned)
                        cardDivider()
                        clockActionRow(title: "Export preferences",
                                       subtitle: "Save places and settings as JSON",
                                       actionTitle: "Export") { exportPrefs() }
                        cardDivider()
                        clockActionRow(title: "Import preferences",
                                       subtitle: "Replace places and settings from a file",
                                       actionTitle: "Import") { importPrefs() }
                    }
                }
            }
        }
    }

    private func settingsSection<Content: View>(_ title: String,
                                                @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: title)
            content()
        }
    }

    private func cardDivider() -> some View {
        Divider().overlay(Color.bridgeSeparator.opacity(0.5))
    }

    private func clockToggleRow(_ title: String, subtitle: String,
                                isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Color.accentColor)
        }
    }

    private func clockPickerRow<T: Hashable>(_ label: String,
                                             selection: Binding<T>,
                                             options: [(value: T, title: String)]) -> some View {
        HStack {
            Text(label).font(.system(size: 13))
            Spacer()
            Picker("", selection: selection) {
                ForEach(options, id: \.value) { opt in
                    Text(opt.title).tag(opt.value)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
    }

    private func clockActionRow(title: String, subtitle: String,
                                actionTitle: String,
                                action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(action: action) {
                Text(actionTitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.bridgeAccentSoft)
                    )
            }
            .buttonStyle(.plain)
        }
    }

    /// The shortcut recorder styled as a settings row: label left, capture
    /// field right-aligned like the pickers.
    private func clockShortcutRow() -> some View {
        HStack {
            Text("Global shortcut").font(.system(size: 13))
            Spacer()
            HotKeyRecorder()
        }
    }

    private func exportPrefs() {
        guard let json = model.exportPreferences() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "LinkClock-prefs.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            try? json.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func importPrefs() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let json = try? String(contentsOf: url, encoding: .utf8) else { return }
        // Clocker-style replace confirmation.
        let alert = NSAlert()
        alert.messageText = "Import preferences?"
        alert.informativeText = "This replaces your current places and settings."
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            _ = model.importPreferences(json, replace: true)
        }
    }

    /// ←/→ nudge the scroller 15 min and ⌥R resets it, while the panel is open.
    /// A local key monitor is used (no global permission needed); it's ignored
    /// whenever a text field is first responder so typing isn't hijacked.
    private func installScrollerKeys() {
        guard model.settings.scrollerEnabled, scrollerKeyMonitor == nil else { return }
        scrollerKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Don't steal keys from text entry (type-a-time, search, labels).
            if let fr = NSApp.keyWindow?.firstResponder, fr is NSTextView || fr is NSTextField {
                return event
            }
            switch event.keyCode {
            case 123: // left arrow
                model.nudgeScroller(-900)
                return nil
            case 124: // right arrow
                model.nudgeScroller(900)
                return nil
            case 15: // 'r'
                if event.modifierFlags.contains(.option) {
                    model.resetScroller()
                    return nil
                }
                return event
            default:
                return event
            }
        }
    }
}

/// Drop target for drag-to-reorder. `dropEntered` performs the live move so the
/// list reorders as the drag hovers each row; the Home row drops to the front.
private struct PlaceRowDropDelegate: DropDelegate {
    let model: ClockModel
    let target: ClockPlace

    func validateDrop(info: DropInfo) -> Bool {
        guard let dragged = model.draggingPlaceID, dragged != target.id else { return false }
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let dragged = model.draggingPlaceID, dragged != target.id else { return }
        if target.id == ClockHome.place.id {
            model.movePlaceToFront(draggedID: dragged)
        } else {
            model.movePlaceLive(draggedID: dragged, beforeTargetID: target.id)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        model.draggingPlaceID = nil
        return true
    }

    func dropExited(info: DropInfo) {
        // Keep draggingPlaceID so re-entering another row still works.
    }
}

// MARK: - Place row

private struct PlaceRow: View {
    let place: ClockPlace
    @ObservedObject private var model = ClockModel.shared
    @State private var editingLabel = false
    @State private var labelDraft = ""

    private var tz: TimeZone { place.timeZone }
    private var isHome: Bool { place.id == ClockHome.place.id }

    var body: some View {
        let d = model.displayNow
        HStack(spacing: 10) {
            // Day/night icon
            Image(systemName: isNight(d) ? "moon.stars" : "sun.max")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                if editingLabel {
                    TextField("Label", text: $labelDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                        .onSubmit { commitLabel() }
                } else {
                    Text(place.displayLabel)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(ClockFormat.timeString(date: d, timeZone: tz,
                                                use24Hour: model.settings.timeFormat24,
                                                showSeconds: model.settings.showSeconds))
                        .font(.callout.monospacedDigit())
                    Text(ClockFormat.dayLabel(date: d, place: tz, reference: TimeZone.current,
                                              mode: model.settings.dayDisplay))
                        .font(.caption).foregroundStyle(.secondary)
                    if isWeekend(d) {
                        Text("Wknd").font(.caption2).foregroundStyle(.orange)
                    }
                }
                HStack(spacing: 6) {
                    Text(offsetText)
                        .font(.caption).foregroundStyle(.secondary)
                    if model.settings.showSunriseSunset, let coords = place.coordinates {
                        sunText(d, coords: coords)
                    }
                }
            }
            Spacer()
            Image(systemName: place.showInMenuBar ? "checkmark.circle.fill" : "circle")
                .font(.caption)
                .foregroundStyle(place.showInMenuBar ? Color.accentColor : Color.secondary.opacity(0.4))
                .help("Show in menu bar")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture { copyRow() }
        .contextMenu { rowMenu }
        .onTapGesture(count: 2) { startEditing() }
    }

    private var offsetText: String {
        let mins = ClockFormat.offsetMinutes(place: tz, reference: TimeZone.current, date: model.displayNow)
        return ClockFormat.offsetLabel(minutes: mins)
    }

    @ViewBuilder
    private func sunText(_ d: Date, coords: (lat: Double, lon: Double)) -> some View {
        let times = ClockSolar.sunTimes(latitude: coords.lat, longitude: coords.lon,
                                       date: d, timeZone: tz)
        if let sr = times.sunrise, let ss = times.sunset {
            let use24 = model.settings.timeFormat24
            Text("\(ClockSolar.formatTime(sr, timeZone: tz, use24Hour: use24)) – \(ClockSolar.formatTime(ss, timeZone: tz, use24Hour: use24))")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func isNight(_ d: Date) -> Bool {
        var cal = Calendar.current; cal.timeZone = tz
        let h = cal.component(.hour, from: d)
        return h < 6 || h >= 18
    }

    private func isWeekend(_ d: Date) -> Bool {
        var cal = Calendar.current; cal.timeZone = tz
        let wd = cal.component(.weekday, from: d)
        return wd == 1 || wd == 7
    }

    private func copyRow() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.copyString(for: place), forType: .string)
        model.showCopiedToast()
        let pb = NSPasteboard.general
        _ = pb
    }

    private func startEditing() {
        guard !isHome else { return }
        labelDraft = place.customLabel ?? place.name
        editingLabel = true
    }

    private func commitLabel() {
        editingLabel = false
        model.renamePlace(place, to: labelDraft)
    }

    @ViewBuilder
    private var rowMenu: some View {
        Button("Rename") { startEditing() }
        Button(isHome ? (model.homeInMenuBar ? "Hide from menu bar" : "Show in menu bar")
               : (place.showInMenuBar ? "Hide from menu bar" : "Show in menu bar")) {
            if isHome { model.homeInMenuBar.toggle() } else { model.toggleMenuBar(place) }
        }
        Button("Copy") { copyRow() }
        if !isHome {
            Divider()
            Button("Remove", role: .destructive) { model.removePlace(place) }
        }
    }
}

// MARK: - Add place sheet

struct AddPlaceSheet: View {
    @Binding var query: String
    @Binding var results: [ClockSearchResult]
    let onPick: (ClockSearchResult) -> Void
    @ObservedObject private var model = ClockModel.shared
    @State private var hoveringID: String?

    private var referenceZone: TimeZone {
        model.places.first?.timeZone ?? TimeZone.current
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search for a city or time zone", text: $query)
                .textFieldStyle(.roundedBorder)
                .font(.callout)
                .onChange(of: query) { q in runSearch(q) }
                .onAppear {
                    ClockCityIndex.shared.load()
                    runSearch(query)
                }

            ScrollView {
                LinkCard {
                    VStack(spacing: 0) {
                        if results.isEmpty {
                            Text(query.trimmingCharacters(in: .whitespaces).isEmpty
                                 ? "Search for a city or time zone"
                                 : "No results. Try the exact name.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(Array(results.prefix(30).enumerated()), id: \.element.id) { i, r in
                                if i > 0 {
                                    Divider().overlay(Color.bridgeSeparator.opacity(0.5))
                                }
                                resultRow(r)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: 340)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .onDisappear { ClockCityIndex.shared.unload() }
    }

    private func resultRow(_ r: ClockSearchResult) -> some View {
        let tz = TimeZone(identifier: r.timeZoneID) ?? TimeZone.current
        let now = Date()
        let mins = ClockFormat.offsetMinutes(place: tz, reference: referenceZone, date: now)
        let time = ClockFormat.timeString(date: now, timeZone: tz,
                                          use24Hour: model.settings.timeFormat24,
                                          showSeconds: false)
        let offset = ClockFormat.offsetLabel(minutes: mins)
        return Button { onPick(r) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !r.detail.isEmpty {
                        Text(r.detail)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(time)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text(offset)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(hoveringID == r.id ? Color.bridgeCardHover : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveringID = $0 ? r.id : (hoveringID == r.id ? nil : hoveringID) }
    }

    private func runSearch(_ q: String) {
        ClockCityIndex.shared.load()
        results = ClockSearch.search(q, cities: ClockCityIndex.shared.records, limit: 30)
    }
}

// MARK: - Calendar month grid + event row

private struct MonthGrid: View {
    @ObservedObject private var cal = ClockCalendar.shared
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    /// One cell of the month grid: the date plus whether it belongs to the
    /// visible month (adjacent-month days render dimmed).
    private struct DayCell: Identifiable {
        let id: Date
        let inMonth: Bool
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Button { shiftMonth(-1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain).font(.caption)
                Text(monthTitle).font(.caption.weight(.semibold))
                Button { shiftMonth(1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.plain).font(.caption)
                Spacer()
                Button("Today") { cal.selectedDay = Date(); cal.visibleMonth = Date() }
                    .font(.caption2).buttonStyle(.plain).foregroundStyle(Color.accentColor)
            }
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, s in
                    Text(s).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
                ForEach(gridDays) { cell in
                    dayCell(cell)
                }
            }
        }
    }

    private var monthTitle: String {
        let f = DateFormatter(); f.dateFormat = "MMMM yyyy"; return f.string(from: cal.visibleMonth)
    }

    /// Weekday header letters ordered from the user's first weekday.
    private var weekdaySymbols: [String] {
        let gcal = Calendar.current
        let names = ["S", "M", "T", "W", "T", "F", "S"] // index = weekday-1 (Sun=0)
        var out: [String] = []
        for i in 0..<7 {
            let wd = (gcal.firstWeekday - 1 + i) % 7 // 0=Sun..6=Sat
            out.append(names[wd])
        }
        return out
    }

    /// Full grid: leading days from the previous month, the visible month, and
    /// trailing days from the next. Always exactly 6 rows (42 cells) so the
    /// popover never resizes when the month goes from 5 to 6 week rows.
    private var gridDays: [DayCell] {
        let gcal = Calendar.current
        let comps = gcal.dateComponents([.year, .month], from: cal.visibleMonth)
        guard let firstOfMonth = gcal.date(from: comps) else { return [] }
        // Columns start at firstWeekday; find how many leading cells precede the 1st.
        let firstWD = gcal.component(.weekday, from: firstOfMonth) // 1=Sun..7=Sat
        let lead = (firstWD - gcal.firstWeekday + 7) % 7
        let total = 42
        guard let gridStart = gcal.date(byAdding: .day, value: -lead, to: firstOfMonth) else { return [] }
        var cells: [DayCell] = []
        cells.reserveCapacity(total)
        for i in 0..<total {
            guard let d = gcal.date(byAdding: .day, value: i, to: gridStart) else { continue }
            let inMonth = gcal.isDate(d, equalTo: firstOfMonth, toGranularity: .month)
            cells.append(DayCell(id: d, inMonth: inMonth))
        }
        return cells
    }

    private func shiftMonth(_ delta: Int) {
        if let d = Calendar.current.date(byAdding: .month, value: delta, to: cal.visibleMonth) {
            cal.visibleMonth = d
        }
    }

    @ViewBuilder
    private func dayCell(_ cell: DayCell) -> some View {
        let day = cell.id
        let hasEvents = !cal.events(on: day).isEmpty
        let hasReminders = !cal.reminders(on: day).isEmpty
        let isSel = Calendar.current.isDate(day, inSameDayAs: cal.selectedDay)
        let isToday = Calendar.current.isDateInToday(day)
        Button {
            cal.selectedDay = day
            // Jump the grid to the day if it's in an adjacent month.
            if !cell.inMonth { cal.visibleMonth = day }
        } label: {
            VStack(spacing: 1) {
                Text("\(Calendar.current.component(.day, from: day))")
                    .font(.system(size: 10, weight: isToday ? .bold : .regular))
                    .foregroundStyle(isSel ? Color.white
                                     : (isToday ? Color.accentColor
                                                : (cell.inMonth ? Color.primary : Color.secondary)))
                Circle().fill(isSel ? Color.white : Color.accentColor)
                    .frame(width: 3, height: 3)
                    .opacity((hasEvents || hasReminders) ? 1 : 0)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            .background(isSel ? Color.accentColor : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .opacity(cell.inMonth ? 1 : 0.45)
        }
        .buttonStyle(.plain)
    }
}

private struct EventRow: View {
    let event: ClockCalendar.Event
    var compact = false
    @ObservedObject private var cal = ClockCalendar.shared

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .font(.system(size: compact ? 11 : 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let url = event.joinURL {
                capsuleButton(ClockCalendar.provider(for: url).title) {
                    NSWorkspace.shared.open(url)
                }
            } else {
                capsuleButton("Open") { cal.openInCalendar(event) }
            }
        }
        .padding(.vertical, 2)
    }

    private func capsuleButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.bridgeAccentSoft)
                )
        }
        .buttonStyle(.plain)
    }

    private var subtitle: String {
        if event.isAllDay { return "All day · \(event.calendarTitle)" }
        let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none
        return "\(f.string(from: event.start)) · \(event.calendarTitle)"
    }
}

/// A reminder shown under the day's events.
private struct ReminderRow: View {
    let reminder: ClockCalendar.Reminder

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "bell")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(reminder.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none
        var s = f.string(from: reminder.due)
        if let tzid = reminder.timeZoneID, tzid != TimeZone.current.identifier {
            s += " · \(reminder.timeZoneID ?? "")"
        }
        return "Reminder · \(s)"
    }
}

// MARK: - New event + reminder (inline pages)

/// New Event form rendered inline in the popover (a .sheet would close the
/// transient NSPopover). Date pickers use the field style so no popup window
/// can steal focus.
private struct NewEventForm: View {
    let onClose: () -> Void
    @State private var title = ""
    @State private var start = Date()
    @State private var end = Date().addingTimeInterval(3600)
    @State private var alertIndex = 0
    @State private var error: String?
    @ObservedObject private var cal = ClockCalendar.shared
    private let alertOptions: [(String, Int?)] = [
        ("None", nil), ("At time of event", 0), ("5 minutes before", 5),
        ("15 minutes before", 15), ("30 minutes before", 30),
        ("1 hour before", 60), ("1 day before", 1440),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            formField("Title", text: $title)
            DatePicker("Start", selection: $start)
                .datePickerStyle(.field)
            DatePicker("End", selection: $end)
                .datePickerStyle(.field)
            Picker("Alert", selection: $alertIndex) {
                ForEach(0..<alertOptions.count, id: \.self) { i in Text(alertOptions[i].0).tag(i) }
            }
            .pickerStyle(.menu)
            if let e = error { Text(e).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { onClose() }
                Button("Save") { save() }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func formField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            TextField(label, text: text).textFieldStyle(.roundedBorder)
        }
    }

    private func save() {
        let mins = alertOptions[alertIndex].1
        // "At time of event" => 0 => treat as a 0-minute alarm? Clocker uses none.
        let alarm = (mins == 0) ? nil : mins
        Task {
            let err = await cal.createEvent(title: title, start: start, end: end,
                                            calendarID: cal.calendars.first?.calendarIdentifier,
                                            alertMinutes: alarm)
            if let err = err { self.error = err } else { onClose() }
        }
    }
}

private struct ReminderForm: View {
    let onClose: () -> Void
    @State private var title = ""
    @State private var due = Date().addingTimeInterval(3600)
    @State private var placeIndex = 0
    @State private var error: String?
    @ObservedObject private var model = ClockModel.shared
    @ObservedObject private var cal = ClockCalendar.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Title").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Title", text: $title).textFieldStyle(.roundedBorder)
            }
            DatePicker("Due", selection: $due)
                .datePickerStyle(.field)
            Picker("Time zone", selection: $placeIndex) {
                ForEach(Array(model.allPlaces.enumerated()), id: \.element.id) { i, p in
                    Text(p.displayLabel).tag(i)
                }
            }
            .pickerStyle(.menu)
            if let e = error { Text(e).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { onClose() }
                Button("Save") { save() }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func save() {
        let places = model.allPlaces
        let tz = placeIndex < places.count ? places[placeIndex].timeZone : nil
        Task {
            let err = await cal.createReminder(title: title, due: due, timeZone: tz)
            if let err = err { self.error = err } else { onClose() }
        }
    }
}

// MARK: - Hotkey recorder

private struct HotKeyRecorder: View {
    @ObservedObject private var model = ClockModel.shared
    @State private var recording = false
    @State private var captured: (keyCode: UInt32, mods: UInt32)? = nil

    var body: some View {
        Text(recording ? "Press shortcut…" : shortcutLabel)
            .font(.system(size: 12, weight: .medium).monospaced())
            .foregroundStyle(recording ? Color.accentColor : .secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .onTapGesture { startRecording() }
            .background(HotKeyRecorderMonitor(isActive: $recording) { kc, mods in
                captured = (kc, mods)
                recording = false
                ClockHotKey.shared.register(keyCode: kc, modifiers: mods)
                model.objectWillChange.send()
            })
    }

    private var shortcutLabel: String {
        let kc = UInt32(ClockHotKey.shared.keyCode)
        let mods = UInt32(ClockHotKey.shared.modifiers)
        if kc == 0 { return "None" }
        return "\(modifierSymbols(mods))\(keyName(kc))"
    }

    private func modifierSymbols(_ mods: UInt32) -> String {
        var s = ""
        if mods & UInt32(cmdKey) != 0 { s += "⌘" }
        if mods & UInt32(shiftKey) != 0 { s += "⇧" }
        if mods & UInt32(optionKey) != 0 { s += "⌥" }
        if mods & UInt32(controlKey) != 0 { s += "⌃" }
        return s
    }

    private func keyName(_ kc: UInt32) -> String {
        // Best-effort: map common virtual key codes to glyphs.
        let map: [UInt32: String] = [
            0: "A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",
            16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",24:"=",25:"9",26:"7",27:"-",28:"8",29:"0",
            30:"]",31:"O",32:"U",33:"[",34:"I",35:"P",36:"↩",37:"L",38:"J",39:"'",40:"K",41:";",42:"\\",43:",",
            44:"/",45:"N",46:"M",47:".",48:"⇥",49:"Space",50:"`",51:"⌫",53:"⎋",
            123:"←",124:"→",125:"↓",126:"↑",
        ]
        return map[kc] ?? "Key \(kc)"
    }

    private func startRecording() {
        captured = nil
        recording = true
    }
}

/// Invisible monitor that captures the next key+modifiers while recording.
private struct HotKeyRecorderMonitor: NSViewRepresentable {
    @Binding var isActive: Bool
    let onCapture: (UInt32, UInt32) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = KeyCaptureView()
        v.onCapture = { kc, mods in
            isActive = false
            onCapture(kc, mods)
        }
        v.isActive = isActive
        context.coordinator.view = v
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? KeyCaptureView)?.isActive = isActive
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    class Coordinator { weak var view: KeyCaptureView? }
}

private class KeyCaptureView: NSView {
    var onCapture: ((UInt32, UInt32) -> Void)?
    var isActive = false {
        didSet {
            if isActive { window?.makeFirstResponder(self) }
        }
    }
    override var acceptsFirstResponder: Bool { isActive }
    override func keyDown(with event: NSEvent) {
        guard isActive else { return }
        let mods = UInt32(event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue)
        // Convert NSEvent modifier flags to Carbon modifier mask.
        var carbon: UInt32 = 0
        let f = event.modifierFlags
        if f.contains(.command) { carbon |= UInt32(cmdKey) }
        if f.contains(.shift) { carbon |= UInt32(shiftKey) }
        if f.contains(.option) { carbon |= UInt32(optionKey) }
        if f.contains(.control) { carbon |= UInt32(controlKey) }
        _ = mods
        onCapture?(UInt32(event.keyCode), carbon)
    }
}

private struct ClockContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
