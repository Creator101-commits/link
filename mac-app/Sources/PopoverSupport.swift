import SwiftUI
import AppKit

// MARK: - Shared menu-bar popover support (Link + Clock)

/// Entrance animation applied to a popover's SwiftUI root: scale 0.96 and
/// opacity 0 anchored at the top, easing to identity with a snappy spring.
/// Skipped entirely when the system asks for reduced motion.
private struct PopoverEntrance: ViewModifier {
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(shown ? 1 : 0.96, anchor: .top)
            .opacity(shown ? 1 : 0)
            .onAppear {
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    shown = true
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        shown = true
                    }
                }
            }
    }
}

extension View {
    /// Shared menu-bar popover entrance. Apply once to the content root.
    func popoverEntrance() -> some View {
        modifier(PopoverEntrance())
    }

    /// Hides the keyboard focus ring that lands on the first button when a
    /// popover opens.
    @ViewBuilder
    func noFocusRings() -> some View {
        if #available(macOS 14.0, *) { focusEffectDisabled() } else { self }
    }
}

/// Guarantees that only one menu-bar popover (Link or Clock) is open at a
/// time. Each controller registers a close closure; `claim(_:)` is called
/// right before a popover shows and closes every other registered popover.
final class PopoverCoordinator {
    static let shared = PopoverCoordinator()
    private init() {}

    private struct Entry {
        weak var owner: AnyObject?
        let close: () -> Void
    }

    private var entries: [Entry] = []

    func register(_ owner: AnyObject, close: @escaping () -> Void) {
        entries.removeAll { $0.owner == nil }
        entries.append(Entry(owner: owner, close: close))
    }

    func unregister(_ owner: AnyObject) {
        entries.removeAll { $0.owner == nil || $0.owner === owner }
    }

    /// Close every registered popover except `owner`. Call before showing.
    func claim(_ owner: AnyObject) {
        entries.removeAll { $0.owner == nil }
        for entry in entries where entry.owner !== owner {
            entry.close()
        }
    }
}
