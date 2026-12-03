import AppKit
import SwiftUI

// Snapshot harness: renders LinkMenuView offscreen-ish for design/screenshots.
// Usage: LinkSnapshot <screen> <light|dark> <out.png>
//   screen: not-paired | devices | notifications | transfers | settings
// No networking, no Bluetooth, no Wi-Fi changes: LinkModel(startServer: false).

let args = CommandLine.arguments
guard args.count >= 4 else {
    FileHandle.standardError.write("usage: LinkSnapshot <screen> <light|dark> <out.png>\n".data(using: .utf8)!)
    exit(2)
}
let screen = args[1]
let mode = args[2]
let outPath = args[3]

let model = LinkModel(startServer: false)
let notifManager = LinkNotificationManager.shared
let fileManager = LinkFileTransferManager.shared

// Render the documented glass fallback so switches/icons/cards rasterize
// identically under cacheDisplay (glassEffect does not rasterize offscreen).
LinkGlass.forceFallback = true

// Deterministic paired state per screen.
switch screen {
case "not-paired":
    model.pairedDevice = nil
    model.connectedDevice = nil
    model.isConnected = false
    model.connectedDevicesList = []
    model.selectedTab = .devices
case "devices":
    MainActor.assumeIsolated { injectPhaseAState() }
    model.pairedDevice = "Pixel 8"
    model.connectedDevice = "Pixel 8"
    model.isConnected = true
    model.connectedDevicesList = [
        ConnectedDeviceInfo(id: UUID(), name: "Pixel 8", ip: "192.168.1.42", isConnected: true),
        ConnectedDeviceInfo(id: UUID(), name: "Galaxy S24", ip: "Bluetooth", isConnected: true),
    ]
    model.selectedTab = .devices
case "notifications":
    model.pairedDevice = "Pixel 8"
    model.connectedDevice = "Pixel 8"
    model.isConnected = true
    model.selectedTab = .notifications
    MainActor.assumeIsolated { injectPhaseAApps() }
    injectSampleNotifications()
case "transfers":
    model.pairedDevice = "Pixel 8"
    model.connectedDevice = "Pixel 8"
    model.isConnected = true
    model.connectedDevicesList = [
        ConnectedDeviceInfo(id: UUID(), name: "Pixel 8", ip: "192.168.1.42", isConnected: true),
    ]
    model.selectedTab = .files
    injectSampleTransfers()
case "settings":
    model.pairedDevice = "Pixel 8"
    model.connectedDevice = "Pixel 8"
    model.isConnected = true
    model.selectedTab = .settings
    // Settings toggles ON for the screenshot.
    notifManager.isMasterNotificationsEnabled = true
    notifManager.isMirroringEnabled = true
    notifManager.isMacAlertsForwardingEnabled = true
    notifManager.isSoundEnabled = true
    fileManager.autoAcceptIncomingFiles = true
    FastLinkManager.shared.isFastLinkEnabled = true
    MainActor.assumeIsolated { injectPhaseAApps() }
case "apps-settings":
    model.pairedDevice = "Pixel 8"
    model.connectedDevice = "Pixel 8"
    model.isConnected = true
    model.selectedTab = .settings
    LinkMenuView.snapshotAppsOnly = true
    MainActor.assumeIsolated { injectPhaseAApps() }
case "call-ringing":
    model.pairedDevice = "Pixel 8"
    model.connectedDevice = "Pixel 8"
    model.isConnected = true
    model.selectedTab = .devices
    MainActor.assumeIsolated {
        injectPhaseAApps()
        LinkDeviceStatus.shared.update(from: [
            "battery": 72, "charging": true, "plug": "usb",
            "network": "5G", "signal": 3, "carrier": "Jio", "name": "Pixel 8",
        ])
        LinkCallManager.shared.currentCall = LinkCallManager.CallInfo(
            state: .ringing, name: "Mom", number: "+91 98765 43210",
            direction: "incoming", startedAt: nil
        )
    }
case "wifi-share":
    model.pairedDevice = "Pixel 8"
    model.connectedDevice = "Pixel 8"
    model.isConnected = true
    model.selectedTab = .devices
    MainActor.assumeIsolated {
        injectPhaseAState()
        LinkWifiShare.shared.freezeSSIDForSnapshots = true
        LinkWifiShare.shared.currentSSID = "HomeNetwork-5G"
        LinkWifiShare.shared.state = .sent(ssid: "HomeNetwork-5G")
        LinkPhoneInternet.shared.state = .idle
    }
case "phone-internet":
    model.pairedDevice = "Pixel 8"
    model.connectedDevice = "Pixel 8"
    model.isConnected = true
    model.selectedTab = .devices
    MainActor.assumeIsolated {
        injectPhaseAState()
        LinkWifiShare.shared.freezeSSIDForSnapshots = true
        LinkWifiShare.shared.currentSSID = "HomeNetwork-5G"
        LinkPhoneInternet.shared.state = .connected(ssid: "Pixel 8 Hotspot")
        LinkWifiShare.shared.state = .idle
    }
case "clock-main", "clock-scroller", "clock-calendar", "clock-search", "clock-settings":
    injectClockState(screen)
default:
    FileHandle.standardError.write("unknown screen: \(screen)\n".data(using: .utf8)!)
    exit(2)
}

// App icons for sample notifications (rounded tile + letter, per pkg).
func sampleIcon(_ letter: String, _ rgb: (CGFloat, CGFloat, CGFloat)) -> String {
    let size: CGFloat = 128
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return "" }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor(calibratedRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: size, height: size),
                 xRadius: 26, yRadius: 26).fill()
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 64, weight: .bold),
        .foregroundColor: NSColor.white,
    ]
    let str = NSAttributedString(string: letter, attributes: attrs)
    let sz = str.size()
    str.draw(at: NSPoint(x: (size - sz.width) / 2, y: (size - sz.height) / 2))
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { return "" }
    return png.base64EncodedString()
}

func injectSampleNotifications() {
    let cache = LinkAppIconCache.shared
    let icons: [(String, String, String, (CGFloat, CGFloat, CGFloat))] = [
        ("com.whatsapp", "WhatsApp", "W", (0.18, 0.72, 0.29)),
        ("com.instagram.android", "Instagram", "I", (0.55, 0.25, 0.75)),
        ("com.google.android.gm", "Gmail", "G", (0.20, 0.40, 0.80)),
        ("com.mobilityware.solitaire", "Games", "G", (0.60, 0.30, 0.20)),
    ]
    for (pkg, app, letter, rgb) in icons {
        cache.store(pkg: pkg, base64: sampleIcon(letter, rgb))
    }
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    notifManager.activeNotifications = [
        // WhatsApp x3 (newest first) — one carries a reply action.
        LinkNotification(
            id: "snap-wa-1", source: "android", pkg: "com.whatsapp", app: "WhatsApp",
            title: "Family Group", text: "Dad: Call me when free",
            timestamp: now - 30_000,
            actions: [
                LinkNotificationAction(id: 0, title: "Reply", hasInput: true, placeholder: "Reply"),
                LinkNotificationAction(id: 1, title: "Mark as read"),
            ]
        ),
        LinkNotification(
            id: "snap-wa-2", source: "android", pkg: "com.whatsapp", app: "WhatsApp",
            title: "Mom", text: "On my way",
            timestamp: now - 4 * 60_000
        ),
        LinkNotification(
            id: "snap-wa-3", source: "android", pkg: "com.whatsapp", app: "WhatsApp",
            title: "Weekend Plans", text: "Sarah: Saturday works for me",
            timestamp: now - 9 * 60_000
        ),
        // Instagram x1
        LinkNotification(
            id: "snap-ig-1", source: "android", pkg: "com.instagram.android", app: "Instagram",
            title: "alex.k", text: "Liked your photo: \"Sunset hike\"",
            timestamp: now - 12 * 60_000
        ),
        // Gmail x2
        LinkNotification(
            id: "snap-gm-1", source: "android", pkg: "com.google.android.gm", app: "Gmail",
            title: "GitHub", text: "[bridgeoffline] PR #42 merged",
            timestamp: now - 20 * 60_000
        ),
        LinkNotification(
            id: "snap-gm-2", source: "android", pkg: "com.google.android.gm", app: "Gmail",
            title: "Receipts", text: "Your order has shipped",
            timestamp: now - 50 * 60_000
        ),
    ]
}

/// Shared Phase-A sample state: phone status, app rules, display names.
@MainActor
func injectPhaseAState() {
    LinkDeviceStatus.shared.update(from: [
        "battery": 72, "charging": true, "plug": "usb",
        "network": "5G", "signal": 3, "carrier": "Jio", "name": "Pixel 8",
    ])
}

/// App rules + display names for the APPS settings section and stacks.
@MainActor
func injectPhaseAApps() {
    injectPhaseAState()
    notifManager.appDisplayNames = [
        "com.whatsapp": "WhatsApp",
        "com.instagram.android": "Instagram",
        "com.google.android.gm": "Gmail",
        "com.mobilityware.solitaire": "Games",
    ]
    notifManager.appRules = [
        "com.whatsapp": "high",
        "com.google.android.gm": "quiet",
        "com.mobilityware.solitaire": "off",
        // Instagram stays normal (no rule)
    ]
}

func injectSampleTransfers() {
    let devId = UUID()
    let devName = "Pixel 8"
    let active = FileTransferItem(
        id: "snap-active", fileName: "Quarterly-Report-Final-v3.pdf",
        fileSize: 48 * 1024 * 1024, direction: .outgoing,
        deviceId: devId, deviceName: devName, status: .transferring
    )
    active.bytesTransferred = Int64(Double(active.fileSize) * 0.4)
    active.speedBytesPerSec = 9_400_000
    let done = FileTransferItem(
        id: "snap-done", fileName: "vacation-photos-2026.zip",
        fileSize: 182 * 1024 * 1024, direction: .outgoing,
        deviceId: devId, deviceName: devName, status: .completed
    )
    done.bytesTransferred = done.fileSize
    let failed = FileTransferItem(
        id: "snap-fail", fileName: "setup-app-release.apk",
        fileSize: 64 * 1024 * 1024, direction: .incoming,
        deviceId: devId, deviceName: devName, status: .failed("Connection lost during transfer.")
    )
    fileManager.transfers = [active, done, failed]
}

// MARK: - Clock snapshot state

/// Deterministic Clock popover state. Sample places: Home (pinned to
/// America/Chicago), New York, London, Tokyo, Hyderabad; New York + London are
/// flagged for the menu bar. No EventKit prompts, no status item, no monitors.
func injectClockState(_ screen: String) {
    MainActor.assumeIsolated {
        let model = ClockModel.shared
        let cal = ClockCalendar.shared
        ClockModel.clockMenuBarEnabled = false
        ClockHome.snapshotTimeZoneID = "America/Chicago"
        ClockMenuView.snapshotMode = true
        ClockMenuView.snapshotShowSettings = (screen == "clock-settings")
        ClockMenuView.snapshotShowAddPlace = (screen == "clock-search")

        // Reset persisted settings so each screen is deterministic regardless of
        // run order (clock.settings survives in UserDefaults between invocations).
        model.settings.calendarEnabled = false
        model.settings.upcomingEvents = false
        model.settings.remindersEnabled = false
        model.settings.meetingAlertEnabled = false
        model.settings.scrollerEnabled = true
        model.settings.scrollerRange = .oneDay
        model.settings.sortBy = .manual
        model.settings.pinned = false
        model.settings.timeFormat24 = false
        model.settings.showSeconds = false
        model.settings.dayDisplay = .relative
        model.settings.textSize = .standard
        model.settings.showSunriseSunset = true
        model.homeInMenuBar = false
        model.setScroller(0)

        model.places = [
            ClockPlace(name: "New York", timeZoneID: "America/New_York",
                       detail: "New York, United States", latitude: 40.71, longitude: -74.01,
                       population: 8336817, showInMenuBar: true, order: 0),
            ClockPlace(name: "London", timeZoneID: "Europe/London",
                       detail: "London, United Kingdom", latitude: 51.51, longitude: -0.13,
                       population: 8908081, showInMenuBar: true, order: 1),
            ClockPlace(name: "Tokyo", timeZoneID: "Asia/Tokyo",
                       detail: "Tokyo, Japan", latitude: 35.68, longitude: 139.69,
                       population: 13960000, showInMenuBar: false, order: 2),
            ClockPlace(name: "Hyderabad", timeZoneID: "Asia/Kolkata",
                       detail: "Hyderabad, India", latitude: 17.38, longitude: 78.49,
                       population: 6993262, showInMenuBar: false, order: 3),
        ]

        switch screen {
        case "clock-main":
            // Calendar-first layout with access granted but no events, so the
            // pinned month grid + empty day/upcoming cards show the new order.
            model.settings.calendarEnabled = true
            model.settings.upcomingEvents = true
            model.settings.remindersEnabled = true
            cal.authorizationStatus = .authorized
            cal.reminderStatus = .authorized
            cal.events = []
            cal.reminders = []
            cal.selectedDay = Date()
            cal.visibleMonth = Date()
        case "clock-scroller":
            model.settings.scrollerEnabled = true
            model.setScroller(3 * 3600) // shifted +3h
        case "clock-calendar":
            model.settings.calendarEnabled = true
            model.settings.upcomingEvents = true
            model.settings.remindersEnabled = true
            model.settings.meetingAlertEnabled = false
            cal.authorizationStatus = .authorized
            cal.reminderStatus = .authorized
            let now = Date()
            func mk(_ id: String, _ title: String, _ start: Date, _ end: Date,
                    _ calTitle: String, _ join: String?) -> ClockCalendar.Event {
                ClockCalendar.Event(id: id, title: title, start: start, end: end,
                                    isAllDay: false, calendarTitle: calTitle,
                                    joinURL: join.flatMap { URL(string: $0) },
                                    eventIdentifier: nil, calendarItemID: nil,
                                    writableCalendarID: nil)
            }
            let calD = Calendar.current
            let tomorrow = calD.date(byAdding: .day, value: 1, to: now) ?? now
            cal.events = [
                mk("e1", "Team Standup", now.addingTimeInterval(3600), now.addingTimeInterval(5400),
                   "Work", "https://us02web.zoom.us/j/123456789"),
                mk("e2", "1:1 with Sarah", tomorrow.addingTimeInterval(7200), tomorrow.addingTimeInterval(9000),
                   "Work", "https://meet.google.com/abc-defg-hij"),
                mk("e3", "Dentist", now.addingTimeInterval(18000), now.addingTimeInterval(18900),
                   "Personal", nil),
            ]
            cal.reminders = [
                ClockCalendar.Reminder(id: "r1", title: "Buy groceries",
                                       due: now.addingTimeInterval(7200),
                                       timeZoneID: nil, completed: false),
                ClockCalendar.Reminder(id: "r2", title: "Call the dentist",
                                       due: tomorrow.addingTimeInterval(3600),
                                       timeZoneID: nil, completed: false),
            ]
            cal.selectedDay = now
            cal.visibleMonth = now
        case "clock-search":
            // Pre-load the real city dataset so search("lon") returns London.
            for path in ["Resources/cities.tsv", "../Resources/cities.tsv"] {
                if let s = try? String(contentsOfFile: path, encoding: .utf8) {
                    ClockCityIndex.shared.load(tsv: s)
                    break
                }
            }
        default:
            break
        }
    }
}

// MARK: - Render window

let appearance: NSAppearance.Name = (mode == "dark") ? .darkAqua : .aqua
let isClock = screen.hasPrefix("clock-")
let hosting: NSHostingController<AnyView>
if isClock {
    let root: AnyView = AnyView(ClockMenuView())
    hosting = NSHostingController(rootView: root)
} else {
    hosting = NSHostingController(rootView: AnyView(LinkMenuView(model: model)))
}
if #available(macOS 13.0, *) {
    hosting.sizingOptions = [.preferredContentSize]
}
let shotScreen = NSScreen.screens.first { $0.backingScaleFactor >= 2 } ?? NSScreen.main
let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 360, height: 100),
    styleMask: [.borderless],
    backing: .buffered,
    defer: false,
    screen: shotScreen
)
window.appearance = NSAppearance(named: appearance)
window.backgroundColor = NSColor.windowBackgroundColor
window.isOpaque = true
window.contentViewController = hosting
window.orderFrontRegardless()
window.makeKeyAndOrderFront(nil)
NSApp.setActivationPolicy(.regular)
NSApp.activate(ignoringOtherApps: true)

// Let SwiftUI lay out, then size the window to the view.
hosting.view.layoutSubtreeIfNeeded()
RunLoop.main.run(until: Date().addingTimeInterval(0.4))
hosting.view.layoutSubtreeIfNeeded()
let fit = hosting.view.fittingSize
let height = max(200, ceil(fit.height))
window.setContentSize(NSSize(width: 360, height: height))
if let f = shotScreen?.visibleFrame {
    window.setFrameOrigin(NSPoint(x: f.midX - 180, y: max(f.minY, f.maxY - height)))
}
RunLoop.main.run(until: Date().addingTimeInterval(0.3))

// Prefer a real on-screen capture (renders materials/vibrancy like the popover).
var captured = false
if let winID = Optional(window.windowNumber) {
    let tmp = outPath + ".tmp.png"
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    proc.arguments = ["-x", "-o", "-l", String(winID), tmp]
    try? proc.run()
    proc.waitUntilExit()
    if proc.terminationStatus == 0, let attrs = try? FileManager.default.attributesOfItem(atPath: tmp),
       (attrs[.size] as? Int ?? 0) > 1000 {
        try? FileManager.default.removeItem(atPath: outPath)
        try? FileManager.default.moveItem(atPath: tmp, toPath: outPath)
        captured = true
    } else {
        try? FileManager.default.removeItem(atPath: tmp)
    }
}

if !captured {
    // Fallback: cacheDisplay into a bitmap (no screen-recording permission needed).
    guard let view = window.contentView else { exit(1) }
    view.layoutSubtreeIfNeeded()
    let bounds = view.bounds
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(bounds.width), pixelsHigh: Int(bounds.height),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { exit(1) }
    view.cacheDisplay(in: bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
    try? png.write(to: URL(fileURLWithPath: outPath))
    FileHandle.standardError.write("note: used cacheDisplay fallback for \(outPath)\n".data(using: .utf8)!)
}

window.orderOut(nil)
exit(0)
