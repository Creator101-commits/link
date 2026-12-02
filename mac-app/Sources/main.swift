import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Status Item Drag & Drop Overlay View

final class StatusItemDropOverlayView: NSView {
    var onDragEntered: (() -> Void)?
    var onFilesDropped: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    // Pass normal mouse clicks through to NSStatusBarButton underneath
    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            DispatchQueue.main.async { [weak self] in
                self?.onDragEntered?()
            }
            return .copy
        }
        return []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            return false
        }
        DispatchQueue.main.async { [weak self] in
            self?.onFilesDropped?(urls)
        }
        return true
    }
}

// MARK: - App Delegate

class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private let model = LinkModel()
    private var lastPopoverCloseTime: TimeInterval = 0
    private var isAnimatingClose = false
    private var isFinishingAnimatedClose = false
    private var closeGeneration = 0

    // .stationary keeps the popover in place during Show Desktop ("click wallpaper
    // to reveal desktop") and Mission Control while it fades out after an outside
    // click; .ignoresCycle restores the default _NSPopoverWindow has on its own.
    private static let popoverWindowBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary
    ]
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let iconPath = Bundle.main.path(forResource: "Link", ofType: "icns"),
           let appIcon = NSImage(contentsOfFile: iconPath) {
            NSApp.applicationIconImage = appIcon
        }
        NSApp.servicesProvider = self
        setupStatusItem()
        setupPopover()
        // Second menu-bar status item for the Clock tool (respects the
        // "Show Clock in menu bar" toggle in Settings).
        ClockStatusController.shared.applyVisibility()
    }
    
    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem?.button else { return }
        
        button.image = createLinkTemplateIcon()
        button.imagePosition = .imageOnly
        button.action = #selector(togglePopover)
        button.target = self
        button.sendAction(on: [.leftMouseDown])

        let dropOverlay = StatusItemDropOverlayView(frame: button.bounds)
        dropOverlay.autoresizingMask = [.width, .height]
        dropOverlay.onDragEntered = { [weak self] in
            guard let self = self else { return }
            if self.model.selectedTab != .files {
                self.model.selectedTab = .files
            }
            self.showPopover()
        }
        dropOverlay.onFilesDropped = { [weak self] urls in
            guard let self = self else { return }
            self.handleIncomingSharedFiles(urls)
        }
        button.addSubview(dropOverlay)
    }
    
    private func setupPopover() {
        let pop = NSPopover()
        pop.behavior = .transient
        // Native open animation; the SwiftUI entrance on the content root adds
        // the scale/fade. animates is toggled off around close() so the custom
        // fade doesn't double-animate (see closePopoverAnimated).
        pop.animates = true
        pop.delegate = self
        PopoverCoordinator.shared.register(self) { [weak self] in
            self?.closePopoverAnimated()
        }
        // The NSHostingController is created lazily in showPopover and released
        // in popoverDidClose so the SwiftUI view tree isn't kept alive while
        // the popover is closed.
        self.popover = pop
        
        model.onSizeChangeRequested = { [weak self] in
            DispatchQueue.main.async {
                self?.applyPopoverSize()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
                    self?.applyPopoverSize()
                }
            }
        }
    }
    
    private func applyPopoverSize() {
        guard let pop = popover, let controller = pop.contentViewController else { return }

        controller.view.invalidateIntrinsicContentSize()
        controller.view.layoutSubtreeIfNeeded()
        let fitting = controller.view.fittingSize
        
        let rawTargetHeight: CGFloat
        if fitting.height > 150 {
            rawTargetHeight = ceil(fitting.height)
        } else {
            let isPaired = model.isConnected || model.pairedDevice != nil
            let notifCount = LinkNotificationManager.shared.activeNotifications.count
            if !isPaired {
                rawTargetHeight = 494
            } else if model.selectedTab == .devices && model.showPairingSection {
                rawTargetHeight = 658
            } else if model.selectedTab == .devices {
                let devCount = max(1, model.connectedDevicesList.count)
                rawTargetHeight = 240 + CGFloat(devCount) * 75.0
            } else if model.selectedTab == .files {
                let txCount = LinkFileTransferManager.shared.transfers.count
                rawTargetHeight = txCount == 0 ? 310 : min(340 + CGFloat(txCount) * 70.0, 580.0)
            } else if model.selectedTab == .settings {
                rawTargetHeight = 460
            } else {
                rawTargetHeight = notifCount == 0 ? 444 : min(444 + CGFloat(notifCount) * 85.0, 620.0)
            }
        }

        let screenVisibleHeight = (statusItem?.button?.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let maxAllowedHeight = max(420, floor(screenVisibleHeight - 36))
        let targetHeight = min(rawTargetHeight, maxAllowedHeight)
        
        let newSize = NSSize(width: 360, height: targetHeight)
        if pop.contentSize != newSize {
            pop.contentSize = newSize
        }
        if let window = controller.view.window {
            window.collectionBehavior = Self.popoverWindowBehavior
        }
    }
    
    @objc private func togglePopover() {
        guard let pop = popover else { return }
        let now = CACurrentMediaTime()
        if pop.isShown {
            closePopoverAnimated()
            lastPopoverCloseTime = now
            return
        }
        // If the popover was closed by a click outside or on the status item within 300ms, ignore reopening
        if now - lastPopoverCloseTime < 0.3 {
            return
        }
        showPopover()
    }

    private func showPopover(forceBringToFront: Bool = false) {
        guard let button = statusItem?.button, let pop = popover else { return }
        // Only one menu-bar popover at a time: showing Link closes Clock.
        PopoverCoordinator.shared.claim(self)
        if pop.contentViewController == nil {
            let hostingController = NSHostingController(rootView: LinkMenuView(model: model).popoverEntrance())
            if #available(macOS 13.0, *) {
                hostingController.sizingOptions = [.preferredContentSize]
            }
            pop.contentViewController = hostingController
        }
        LinkNotificationManager.shared.checkNotificationAuth()
        applyPopoverSize()

        NSApp.activate(ignoringOtherApps: true)

        if forceBringToFront {
            // Prevent immediate auto-dismissal while Finder is closing its context menu
            pop.behavior = .applicationDefined
        }

        // Reopened mid-close (e.g. Finder share or drag-and-drop): the popover is
        // still shown, so cancel the close and fade the window back up. Setting
        // alphaValue directly would not stop the in-flight animator() fade to 0.
        var resumingFromClose = false
        if isAnimatingClose {
            isAnimatingClose = false
            closeGeneration += 1  // invalidates the pending close completion
            resumingFromClose = true
        }

        if !pop.isShown {
            // animates = true gives the native open animation; the SwiftUI
            // entrance on the content root adds the scale/fade.
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }

        if let window = pop.contentViewController?.view.window {
            window.collectionBehavior = Self.popoverWindowBehavior
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            if resumingFromClose {
                resumeFromCloseAnimation(window: window)
            }
        }

        applyPopoverSize()

        if forceBringToFront {
            // Restore standard transient click-outside dismissal once the Finder context menu action settles
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self = self, let pop = self.popover else { return }
                pop.behavior = .transient
                self.applyPopoverSize()
            }
        }
    }

    // MARK: - Open / Close Animation
    // Open motion comes from NSPopover's native animation (animates = true) plus
    // the SwiftUI entrance on the content root. Close keeps the custom fade.

    private static let openDuration: TimeInterval = 0.2
    private static let closeDuration: TimeInterval = 0.14
    private static let slideDistance: CGFloat = 8

    /// Reopened while the close fade was still running: fade the window back to
    /// full opacity and drop the slide so the content is clean.
    private func resumeFromCloseAnimation(window: NSWindow) {
        guard let view = popover?.contentViewController?.view else { return }
        view.layer?.removeAnimation(forKey: "bridgeSlide")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Self.openDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }
    }

    private func closePopoverAnimated() {
        guard let pop = popover, pop.isShown, !isAnimatingClose else { return }
        guard let view = pop.contentViewController?.view, let window = view.window else {
            pop.animates = false
            pop.close()
            pop.animates = true
            return
        }
        isAnimatingClose = true
        closeGeneration += 1
        let generation = closeGeneration
        // The reopen debounce in togglePopover() counts from when the close starts.
        lastPopoverCloseTime = CACurrentMediaTime()

        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            view.wantsLayer = true
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = 0
            slide.toValue = Self.slideDistance
            slide.duration = Self.closeDuration
            slide.timingFunction = CAMediaTimingFunction(name: .easeIn)
            slide.fillMode = .forwards
            slide.isRemovedOnCompletion = false
            view.layer?.add(slide, forKey: "bridgeSlide")
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Self.closeDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self = self, self.isAnimatingClose, generation == self.closeGeneration else { return }
            self.isAnimatingClose = false
            self.isFinishingAnimatedClose = true  // keep the delegate from resetting the debounce
            // Disable the native animation just for this close so it doesn't
            // play on top of the custom fade, then restore it for the next open.
            pop.animates = false
            pop.close()  // close() skips popoverShouldClose, so this doesn't loop
            pop.animates = true
            view.layer?.removeAnimation(forKey: "bridgeSlide")
            window.alphaValue = 1
        })
    }

    // MARK: - NSPopoverDelegate

    // Clicks outside / Esc land here for a transient popover: animate out first.
    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        closePopoverAnimated()
        return false
    }

    func popoverWillClose(_ notification: Notification) {
        if !isFinishingAnimatedClose {
            lastPopoverCloseTime = CACurrentMediaTime()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if !isFinishingAnimatedClose {
            lastPopoverCloseTime = CACurrentMediaTime()
        }
        isFinishingAnimatedClose = false
        model.hideAllIpAddresses()
        // Release the SwiftUI view tree while the popover is closed.
        popover?.contentViewController = nil
    }

    // MARK: - Finder Right-Click / Share / Services / Open With Integration

    private func handleIncomingSharedFiles(_ urls: [URL]) {
        let validFiles = urls.filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
        guard !validFiles.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.model.selectedTab = .files
            self.showPopover(forceBringToFront: true)
            self.model.sendFiles(validFiles)

            // Re-trigger slightly later in case the menu bar layout needed an extra cycle
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.showPopover(forceBringToFront: true)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPopover(forceBringToFront: true)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        FastLinkManager.shared.applicationTerminating()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        var fileUrls: [URL] = []
        for url in urls {
            if url.isFileURL {
                fileUrls.append(url)
            } else if url.scheme?.lowercased() == "bridge" {
                if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                   let queryItems = components.queryItems {
                    for item in queryItems where item.name == "path" {
                        if let path = item.value, !path.isEmpty {
                            fileUrls.append(URL(fileURLWithPath: path))
                        }
                    }
                }
            }
        }
        handleIncomingSharedFiles(fileUrls)
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(fileURLWithPath: $0) }
        handleIncomingSharedFiles(urls)
        sender.reply(toOpenOrPrint: .success)
    }

    @objc func shareWithLink(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            handleIncomingSharedFiles(urls)
        }
    }
    
    private func createLinkTemplateIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        if let path2x = Bundle.main.path(forResource: "MenuBarIcon@2x", ofType: "png"),
           let img = NSImage(contentsOfFile: path2x) {
            img.size = size
            img.isTemplate = true
            return img
        }
        if let path = Bundle.main.path(forResource: "MenuBarIcon", ofType: "png"),
           let img = NSImage(contentsOfFile: path) {
            img.size = size
            img.isTemplate = true
            return img
        }
        let fallback = NSImage(size: size)
        fallback.isTemplate = true
        return fallback
    }
}

// MARK: - Application Entry Point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // Menu bar accessory (no dock icon clutter)
app.run()
