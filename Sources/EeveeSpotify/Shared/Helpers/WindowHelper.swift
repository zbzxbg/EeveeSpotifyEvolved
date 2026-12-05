import UIKit

/// The connected scenes' key window and its root view controller.
///
/// Both are resolved on **every access** rather than captured once: a scene reconnects on
/// its own schedule and rebuilds the window and the root view controller underneath it, so
/// a cached pair goes stale. Either can also be absent — the first call can land before any
/// window exists — so both are optional instead of force-unwrapped.
struct WindowHelper {
    static let shared = WindowHelper()

    private init() {}

    private var scenes: [UIWindowScene] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    }

    var window: UIWindow? {
        let windows = scenes.flatMap(\.windows)
        return windows.first(where: { $0.isKeyWindow }) ?? windows.first
    }

    var rootViewController: UIViewController? {
        window?.rootViewController
    }

    func present(_ viewController: UIViewController) {
        rootViewController?.present(viewController, animated: true)
    }

    func dismissCurrentViewController() {
        rootViewController?.dismiss(animated: true)
    }

    func overrideUserInterfaceStyle(_ style: UIUserInterfaceStyle) {
        window?.overrideUserInterfaceStyle = style
    }

    func findFirstSubview(_ regex: String, in view: UIView) -> UIView? {
        for subview in view.subviews {
            if NSStringFromClass(type(of: subview)) ~= regex {
                return subview
            }
            if let found = findFirstSubview(regex, in: subview) {
                return found
            }
        }

        return nil
    }

    func findFirstViewController(_ regex: String) -> UIViewController? {
        guard let rootView = rootViewController?.view else { return nil }
        var result: UIViewController?

        func searchViews(_ view: UIView) {
            if let viewController = self.viewController(for: view) {
                if NSStringFromClass(type(of: viewController)) ~= regex {
                    result = viewController
                    return
                }
            }

            for subview in view.subviews {
                searchViews(subview)
            }
        }

        searchViews(rootView)
        return result
    }

    func viewController(for view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let nextResponder = responder?.next {
            if let viewController = nextResponder as? UIViewController {
                return viewController
            }
            responder = nextResponder
        }
        return nil
    }
}
