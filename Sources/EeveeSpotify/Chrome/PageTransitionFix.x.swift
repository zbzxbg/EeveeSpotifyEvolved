import Foundation
import Orion
import UIKit

/// Pages that manage their own navigation bar (Home, the full-screen search page) can land 54pt low
/// on iOS 26: Spotify only removes the bar when the transition finishes, so its height still counts
/// against the page while it comes in. Take the bar away at the start of the transition instead.
struct PageTransitionFixGroup: HookGroup {}

@objc protocol PageTransitionBarStateProtocol {
    func preferredNavigationBarState() -> Int
}

@objc protocol PageTransitionLiquidGlassBarProtocol {
    func prefersLiquidGlassNavigationBar() -> Bool
}

private var loggedTransitionPages = Set<String>()

private func noteTransitionFixOnce(for page: UIViewController) {
    let name = NSStringFromClass(type(of: page))
    guard loggedTransitionPages.insert(name).inserted else { return }
    writeDebugLog("[PageTransition] \(name) asks for no bar — hiding it before the transition finishes")
}

class PageTransitionFixHook: ClassHook<UINavigationController> {
    typealias Group = PageTransitionFixGroup
    static let targetName = "SPNavigationController"

    func navigationController(
        _ navigationController: UINavigationController,
        willShowViewController page: UIViewController,
        animated: Bool
    ) {
        orig.navigationController(navigationController, willShowViewController: page, animated: animated)

        guard #available(iOS 26.0, *), NewDesignLanguage.isActive else { return }
        let nav = self.target
        guard !nav.isNavigationBarHidden else { return }
        guard page.responds(to: Selector(("preferredNavigationBarState"))) else { return }
        let state = Dynamic.convert(page, to: PageTransitionBarStateProtocol.self).preferredNavigationBarState()
        guard state == 2 else { return }
        if page.responds(to: Selector(("prefersLiquidGlassNavigationBar"))) {
            let glass = Dynamic.convert(page, to: PageTransitionLiquidGlassBarProtocol.self)
                .prefersLiquidGlassNavigationBar()
            if glass { return }
        }
        noteTransitionFixOnce(for: page)
        nav.setNavigationBarHidden(true, animated: animated)
    }
}

func activatePageTransitionFix() {
    guard NSClassFromString(PageTransitionFixHook.targetName) != nil else {
        writeDebugLog("[PageTransition] \(PageTransitionFixHook.targetName) missing — landing fix not installed")
        return
    }
    PageTransitionFixGroup().activate()
    writeDebugLog("[PageTransition] watching \(PageTransitionFixHook.targetName)")
}
