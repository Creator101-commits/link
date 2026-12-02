# Design screenshots

Visual reference captures for the Link rebrand (see `../DESIGN.md`). Mac shots render `LinkMenuView` via `mac-app/scripts/snapshot/main.swift` (`make snapshots` in `mac-app/`); Android shots come from the debug demo mode (`demo_state` intent extra) on a Pixel 8 API 34 emulator.

## macOS (menu-bar popover, 360pt wide)

- `mac-not-paired-light.png` / `mac-not-paired-dark.png` — pairing screen: QR code, pairing code, manual IP entry
- `mac-devices-light.png` / `mac-devices-dark.png` — connected devices list with paired phone entries
- `mac-notifications-light.png` / `mac-notifications-dark.png` — notification list with app icons and action/reply buttons
- `mac-transfers-light.png` / `mac-transfers-dark.png` — transfer list (active ~40%, completed, failed) plus drop zone
- `mac-settings-light.png` / `mac-settings-dark.png` — settings screen
- `mac-call-ringing-light.png` / `mac-call-ringing-dark.png` — incoming call card pinned above the tab strip (Mom, Answer/Decline) with phone status
- `mac-apps-settings-light.png` / `mac-apps-settings-dark.png` — Settings APPS section: per-app notification level pickers
- `mac-wifi-share-light.png` / `mac-wifi-share-dark.png` — Actions card: "Share Wi-Fi password" in sent state
- `mac-phone-internet-light.png` / `mac-phone-internet-dark.png` — Actions card: "Use phone's internet" connected to "Pixel 8 Hotspot" with Disconnect

Note: captured via `cacheDisplay` fallback (Screen Recording permission not granted to the capture process), so popover vibrancy/materials render as the window background color rather than live material.

## macOS — Clock (second menu-bar item, 360pt wide)

The Clock popover renders `ClockMenuView` in the same harness with injected places (Home = America/Chicago, New York, London, Tokyo, Hyderabad) and deterministic settings; EventKit is faked via `snapshotEvents`/`snapshotReminders`, so no calendar access is requested.

- `mac-clock-main-light.png` / `mac-clock-main-dark.png` — places list (day/night icon, time, day, offset, sunrise/sunset) with the time scroller and type-a-time field
- `mac-clock-scroller-light.png` / `mac-clock-scroller-dark.png` — time scroller shifted +3h; rows show shifted times and the header offers "Back to now"
- `mac-clock-calendar-light.png` / `mac-clock-calendar-dark.png` — month grid with event/reminder dots, selected-day list, and the upcoming events section
- `mac-clock-search-light.png` / `mac-clock-search-dark.png` — add-place search sheet with the query "lon" (offline city index)
- `mac-clock-settings-light.png` / `mac-clock-settings-dark.png` — Clock settings page (time format, scroller, calendar, menu bar, hotkey, pin, import/export)

## Android (Pixel 8, API 34)

- `android-pairing-light.png` / `android-pairing-dark.png` — unpaired pairing screen
- `android-home-light.png` / `android-home-dark.png` — connected home tab
- `android-files-light.png` / `android-files-dark.png` — files tab with active/completed/failed sample transfers
- `android-files-empty-light.png` / `android-files-empty-dark.png` — files tab empty state
- `android-settings-light.png` / `android-settings-dark.png` — settings tab (active tab pill under Settings)
- `android-settings-hotspot-light.png` / `android-settings-hotspot-dark.png` — settings scrolled to the Personal hotspot row ("Pixel 8 Hotspot")
