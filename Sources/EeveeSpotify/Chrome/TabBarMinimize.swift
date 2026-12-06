import Foundation

/// Drives the tab bar's minimized state from the page's scroll position.
///
/// The tab bar itself does not know how to minimize: it is a bare `UITabBar` we stack on top of
/// Spotify's own row, so the system's `UITabBarController` minimize behaviour does not apply.
/// This is the small state machine in between — top of the page means expanded, anything below
/// the hysteresis band means minimized — and `TabBarSystemGlass` does the layout.
///
/// Switching tabs and switching the feature off both force the expanded state: a page that opens
/// at the top should show the full bar, whatever the previous page was doing.
@MainActor
enum TabBarMinimize {

    private static let logTag = "TabBarMin"

    private static var observer: NSObjectProtocol?
    private static var minimized = false

    static var isEnabled: Bool {
        UserDefaults.tabBarMinimizeOnScroll && TabBarSystemGlass.isEnabled
    }

    static func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: ScrollEdgeMeter.didChange, object: nil, queue: .main
        ) { _ in
            onMainThreadSync { reconcile(reason: "scroll") }
        }
        reconcile(reason: "start")
    }

    /// The switch in the tab bar settings page changed.
    static func settingsDidChange() {
        reconcile(reason: "settings")
    }

    /// A new page or tab was selected: show the full bar again.
    static func reset(reason: String) {
        ScrollEdgeMeter.releaseHold()
        update(false, reason: reason)
    }

    /// The collapsed pill was tapped: show the full bar again, whatever the scroll position says.
    ///
    /// The page is still scrolled down, so the plain "below the band ⇒ collapsed" rule would put
    /// the bar straight back and the tap would look ignored. `ScrollEdgeMeter.holdExpanded` keeps
    /// it open until the page scrolls on — resting a finger or scrolling up keeps the full bar,
    /// scrolling further down folds it away again.
    static func expand(reason: String) {
        ScrollEdgeMeter.holdExpanded()
        update(false, reason: reason)
    }

    private static func reconcile(reason: String) {
        guard isEnabled else {
            ScrollEdgeMeter.releaseHold()
            if minimized { update(false, reason: "switch off") }
            return
        }
        update(!ScrollEdgeMeter.isAtTop, reason: reason)
    }

    private static func update(_ value: Bool, reason: String) {
        guard value != minimized else { return }
        minimized = value
        TabBarSystemGlass.setMinimized(value)
        writeDebugLog("[\(logTag)] \(value ? "minimized" : "expanded") (\(reason))")
    }
}
