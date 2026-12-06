import Foundation
import UIKit

/// The current page's main scroll view, reduced to one question: **is this page at the top?**
///
/// KVO on `contentOffset` rather than taking the scroll view's delegate: Spotify's lists own
/// their delegates, and replacing one would drop its scrolling and prefetching behaviour.
/// The delegate is already the only place `scrollViewDidScrollToTop` arrives — that fires when
/// the status bar is tapped, not when the finger scrolls back up, which is the case this needs.
///
/// The "which scroll view" answer changes with every page switch, so it is re-picked every
/// 0.5 s and the observation moves with it. KVO itself keeps the per-frame updates immediate.
///
/// "At the top" is a distance, not `offset == 0`: rubber-banding, changing safe-area insets and
/// pages shorter than the screen all leave a few points behind. Two thresholds (leave at 24,
/// return at 6) form the hysteresis band; with one threshold, a finger resting at the boundary
/// flips the state every frame.
@MainActor
enum ScrollEdgeMeter {

    /// Posted on the main thread when `isAtTop` changes. `object` is nil; read `isAtTop`.
    static let didChange = Notification.Name("EeveeScrollEdgeMeterDidChange")

    /// How far the page has to scroll before it counts as "left the top".
    private static let leaveTop: CGFloat = 24
    /// How close it has to come back before it counts as "at the top" again.
    private static let reachTop: CGFloat = 6
    /// How often the scroll view is re-picked (page switches, transitions, sheets).
    private static let rescanInterval: TimeInterval = 0.5

    private static var observed: UIScrollView?
    private static var observation: NSKeyValueObservation?
    private static var timer: Timer?
    private static var lifecycleTokens: [NSObjectProtocol] = []
    private static var started = false

    /// Only this file writes it; `TabBarMinimize` reads it.
    static var isAtTop = true

    /// Where the page stood when the collapsed bar was tapped open (nil = not re-armed).
    ///
    /// Tapping the pill expands the bar while the page is still scrolled down, so the plain
    /// "below the band ⇒ collapsed" rule would put it straight back. This makes the next
    /// collapse need another `leaveTop` points of scrolling: the bar stays open while the finger
    /// rests or scrolls up, and folds away again as soon as the page moves on down.
    private static var rearmDistance: CGFloat?

    static func start() {
        guard !started else { return }
        started = true

        let center = NotificationCenter.default
        lifecycleTokens.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            onMainThreadSync { suspend() }
        })
        lifecycleTokens.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { _ in
            onMainThreadSync { resume() }
        })

        resume()
    }

    // MARK: - picking the scroll view

    private static func resume() {
        guard timer == nil else { return }
        reconcile()
        let scheduled = Timer.scheduledTimer(withTimeInterval: rescanInterval, repeats: true) { _ in
            onMainThreadSync { reconcile() }
        }
        scheduled.tolerance = rescanInterval * 0.3
        timer = scheduled
    }

    private static func suspend() {
        timer?.invalidate()
        timer = nil
        observation = nil
        observed = nil
    }

    /// Move the observation to whichever scroll view the active page is using now.
    private static func reconcile() {
        guard let window = keyWindow(), let best = bestScrollView(in: window) else {
            observation = nil
            observed = nil
            return
        }
        if best !== observed {
            observed = best
            observation = best.observe(\.contentOffset, options: [.new]) { [weak best] _, _ in
                guard let best else { return }
                onMainThreadSync { ScrollEdgeMeter.note(best) }
            }
        }
        note(best)
    }

    private static func note(_ scrollView: UIScrollView) {
        let distance = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        let leave = rearmDistance.map { armed in armed + leaveTop } ?? leaveTop
        let next = isAtTop ? distance <= leave : distance <= reachTop
        guard next != isAtTop else { return }
        isAtTop = next
        rearmDistance = nil
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// The collapsed bar was tapped open: hold it open until the page scrolls `leaveTop` more.
    ///
    /// This also flips `isAtTop` back to true — that is what makes the meter **post nothing**
    /// until the page really moves on, and it is the same answer the collapsed bar is derived
    /// from, so the two cannot disagree.
    static func holdExpanded() {
        rearmDistance = observed.map { scroll in
            scroll.contentOffset.y + scroll.adjustedContentInset.top
        }
        isAtTop = true
    }

    /// Forget the hold (page switch, switch off): the band applies again from the next event.
    static func releaseHold() {
        rearmDistance = nil
    }

    private static func keyWindow() -> UIWindow? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        return windows.first(where: { $0.isKeyWindow }) ?? windows.first
    }

    /// The largest visible vertical scroll view in the window.
    ///
    /// Horizontal shelves are excluded (their content is taller than it is wide), and so are
    /// short scrollers: a page can have several scroll views, but only the main one should drive
    /// the chrome. Picking by visible area keeps the choice stable while scrolling.
    private static func bestScrollView(in window: UIWindow) -> UIScrollView? {
        var best: (view: UIScrollView, area: CGFloat)?

        func walk(_ view: UIView, _ depth: Int) {
            guard depth <= 40 else { return }
            if let scroll = view as? UIScrollView, isEligible(scroll) {
                let area = scroll.bounds.width * min(scroll.bounds.height, 900)
                if best == nil || area > best!.area {
                    best = (scroll, area)
                }
            }
            for sub in view.subviews { walk(sub, depth + 1) }
        }

        walk(window, 0)
        return best?.view
    }

    private static func isEligible(_ scroll: UIScrollView) -> Bool {
        guard scroll.window != nil, !scroll.isHidden, scroll.alpha > 0.01 else { return false }
        guard scroll.bounds.width > 120, scroll.bounds.height > 120 else { return false }
        // Vertical only: a page's horizontal carousels scroll sideways and must not drive chrome.
        return scroll.alwaysBounceVertical || scroll.contentSize.height > scroll.bounds.height + 1
    }
}
