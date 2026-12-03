import Foundation
import AppKit
import SwiftUI
import Combine

/// Owns the Clock menu-bar status item: its button title/image, the animated
/// popover (or detached pin window), the menu-bar text timer, and the
/// meeting-alert panel. Mutually exclusive with Link's popover via
/// PopoverCoordinator.
@MainActor
final class ClockStatusController: NSObject, NSPopoverDelegate {
    static let shared = ClockStatusController()

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var clockHosting: NSHostingController<AnyView>?
    private var pinWindow: NSPanel?
    private var menubarTimer: Timer?
    private var alertPanel: NSPanel?
    private var alertHosting: NSHostingController<MeetingAlertView>?

    private let model = ClockModel.shared

    /// Whether the clock status item should exist at all (Link settings toggle).
    private(set) var itemVisible = false

    override init() {
        super.init()
        ClockHotKey.shared.onToggle = { [weak self] in self?.togglePanel() }
        // Mutually exclusive with Link's popover.
        PopoverCoordinator.shared.register(self) { [weak self] in self?.closePanel() }
        // React to the "Show Clock in menu bar" toggle (written by Link's
        // Settings page via UserDefaults, keeping that view free of clock deps).
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.applyVisibility()
                self?.refreshMenuBar()
                self?.rescheduleMenubarTimer()
            }
        }
        // React to settings that affect the status item and the menubar timer.
        model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshMenuBar()
                self?.rescheduleMenubarTimer()
            }
            .store(in: &cancellables)

        // Re-align timers when the wall clock, time zone, or wake state changes
        // so menu-bar text never drifts a full interval after sleep/wake.
        for name in [NSWorkspace.didWakeNotification,
                     Notification.Name.NSSystemClockDidChange,
                     Notification.Name.NSSystemTimeZoneDidChange] {
            NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.model.rescheduleTicker()
                    self?.rescheduleMenubarTimer()
                    self?.refreshMenuBar()
                    ClockCalendar.shared.rescheduleAlertTimer()
                }
            }
        }
    }

    private var cancellables = Set<AnyCancellable>()

    // MARK: - Lifecycle

    /// Create or remove the status item per the "Show Clock in menu bar" setting.
    func applyVisibility() {
        let want = ClockModel.clockMenuBarEnabled
        if want && statusItem == nil {
            createStatusItem()
        } else if !want, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            closePanel()
            itemVisible = false
        }
        itemVisible = want
        refreshMenuBar()
        rescheduleMenubarTimer()
    }

    private func createStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        itemVisible = true
        refreshMenuBar()
        rescheduleMenubarTimer()
    }

    // MARK: - Panel open/close

    @objc private func statusItemClicked() {
        guard let button = statusItem?.button else { return }
        // Right-click: nothing extra (context lives in rows); left toggles.
        if NSApp.currentEvent?.type == .rightMouseUp { return }
        togglePanel()
    }

    func togglePanel() {
        if isPanelOpen { closePanel() } else { showPanel() }
    }

    var isPanelOpen: Bool {
        popover?.isShown == true || pinWindow?.isVisible == true
    }

    func showPanel() {
        if model.settings.pinned {
            showPinWindow()
        } else {
            showPopover()
        }
        // Ensure data is fresh.
        model.setPopoverVisible(true)
        ClockCalendar.shared.refreshAuthorization()
        if ClockCalendar.shared.canReadEvents { ClockCalendar.shared.loadEvents() }
        if ClockCalendar.shared.canReadReminders { ClockCalendar.shared.loadReminders() }
        ClockCityIndex.shared.load()
    }

    private func showPopover() {
        guard let button = statusItem?.button else { return }
        if popover == nil {
            let pop = NSPopover()
            pop.behavior = .transient
            pop.animates = true
            pop.delegate = self
            let content = AnyView(ClockMenuView()
                .popoverEntrance()
                .noFocusRings()
                .frame(width: 360))
            clockHosting = NSHostingController(rootView: content)
            if #available(macOS 13.0, *) {
                clockHosting?.sizingOptions = [.preferredContentSize]
            }
            pop.contentViewController = clockHosting
            popover = pop
        }
        PopoverCoordinator.shared.claim(self)
        popover?.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        model.setPopoverVisible(true)
        refreshMenuBar()
        rescheduleMenubarTimer()
    }

    private func showPinWindow() {
        if pinWindow == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 560),
                                styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.title = "Link Clock"
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isMovableByWindowBackground = true
            let content = ClockMenuView()
                .popoverEntrance()
                .noFocusRings()
                .frame(width: 380)
            let host = NSHostingController(rootView: content)
            panel.contentViewController = host
            pinWindow = panel
        }
        // Position near the status item.
        if let screen = NSScreen.main {
            let f = pinWindow!.frame
            pinWindow!.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - f.width - 12,
                                             y: screen.visibleFrame.maxY - f.height - 12))
        }
        pinWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.setPopoverVisible(true)
        rescheduleMenubarTimer()
    }

    func closePanel() {
        if let pop = popover, pop.isShown {
            // Keep the native close animation but ensure animates isn't left off.
            pop.animates = false
            pop.performClose(nil)
            pop.animates = true
        }
        pinWindow?.orderOut(nil)
        model.setPopoverVisible(false)
        ClockCityIndex.shared.unload()
        refreshMenuBar()
        rescheduleMenubarTimer()
    }

    /// Transient close (click-away) also has to restart the menu-bar timer.
    func popoverDidClose(_ notification: Notification) {
        model.setPopoverVisible(false)
        ClockCityIndex.shared.unload()
        rescheduleMenubarTimer()
        refreshMenuBar()
    }

    /// Re-show the Clock popover if it closed while a calendar/reminder
    /// permission prompt held key focus (a transient popover resigns key and
    /// closes). Called after an access request resolves granted; reloads
    /// calendar data so the freshly-authorized events appear.
    func reopenIfNeeded() {
        guard statusItem != nil, !model.settings.pinned, !isPanelOpen else { return }
        showPopover()
        ClockCalendar.shared.refreshAuthorization()
        if ClockCalendar.shared.canReadEvents { ClockCalendar.shared.loadEvents() }
        if ClockCalendar.shared.canReadReminders { ClockCalendar.shared.loadReminders() }
    }

    // MARK: - Menu bar text

    private func refreshMenuBar() {
        guard let item = statusItem, let button = item.button else { return }
        let title = model.menuBarTitle()
        if let title = title {
            // Standard vs compact handled by attributed string / image fallback.
            if model.settings.menuBarMode == .compact {
                button.image = nil
                button.attributedTitle = compactTitle(title)
            } else {
                button.image = nil
                button.title = title
                button.attributedTitle = NSAttributedString(string: "")
            }
        } else {
            // No places -> clock symbol template image.
            button.title = ""
            button.attributedTitle = NSAttributedString(string: "")
            button.image = NSImage(systemSymbolName: "clock", accessibilityDescription: "Clock")
            button.image?.isTemplate = true
        }
        // Crowded hint when 3+ places shown.
        if model.menuBarPlaces.count >= 3 {
            button.toolTip = ClockFormat.crowdedHint
        } else {
            button.toolTip = nil
        }
    }

    /// Compact mode renders each " | "-separated place as its own line.
    private func compactTitle(_ title: String) -> NSAttributedString {
        let joined = ClockFormat.compactLines(title)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 1
        return NSAttributedString(string: joined, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .paragraphStyle: para,
        ])
    }

    /// The single menu-bar timer, active only while the panel is closed and at
    /// least one place is shown in the menu bar. Fires on wall-clock boundaries:
    /// the next whole second when seconds are displayed, else the next minute.
    private func rescheduleMenubarTimer() {
        menubarTimer?.invalidate()
        menubarTimer = nil
        let needsTick = ClockModel.clockMenuBarEnabled
            && !model.menuBarPlaces.isEmpty
            && !model.popoverVisible
        guard needsTick else { return }
        let perSecond = model.settings.showSeconds
        let interval: TimeInterval = perSecond ? 1.0 : 60.0
        let fire = perSecond ? ClockFormat.nextSecondStart() : ClockFormat.nextMinuteStart()
        let t = Timer(fire: fire, interval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshMenuBar() }
        }
        t.tolerance = ClockFormat.timerTolerance(interval: interval)
        RunLoop.main.add(t, forMode: .common)
        menubarTimer = t
    }

    // MARK: - Meeting alert panel

    /// Called each model tick; shows/hides the anchored alert panel.
    func syncMeetingAlert() {
        guard let alert = model.meetingAlert, let button = statusItem?.button else {
            alertPanel?.orderOut(nil)
            return
        }
        if alertHosting == nil {
            alertHosting = NSHostingController(rootView: MeetingAlertView(alert: alert))
        } else {
            alertHosting?.rootView = MeetingAlertView(alert: alert)
        }
        if alertPanel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 90),
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.contentViewController = alertHosting
            alertPanel = panel
        }
        // Anchor under the status item button.
        if let win = button.window {
            let btnScreen = win.convertToScreen(button.convert(button.bounds, to: nil))
            let size = alertPanel!.frame.size
            let origin = NSPoint(x: btnScreen.midX - size.width / 2,
                                 y: btnScreen.minY - size.height - 6)
            alertPanel!.setFrameOrigin(origin)
        }
        alertPanel?.orderFrontRegardless()
    }

    func dismissMeetingAlert() {
        ClockCalendar.shared.dismissAlert()
        alertPanel?.orderOut(nil)
    }
}

/// Small popover-style view for the 1-minute-before meeting alert.
private struct MeetingAlertView: View {
    let alert: ClockModel.MeetingAlertInfo
    @ObservedObject private var cal = ClockCalendar.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Starting soon")
                .font(.caption).foregroundStyle(.secondary)
            Text(alert.title)
                .font(.headline).lineLimit(2)
            Text(alert.timeString)
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                if alert.event.joinURL != nil {
                    Button("Join") { cal.joinAlertEvent() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                Button("Dismiss") { ClockStatusController.shared.dismissMeetingAlert() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 280)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}
