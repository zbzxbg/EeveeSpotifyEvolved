import Foundation
import UIKit
import ObjectiveC.runtime

/// One cell of the double-tap grid over the player.
enum PlayerGestureAction: Int, CaseIterable, Hashable {
    case nothing = 0
    case seekBack
    case seekForward
    case playPause
    case nextTrack
    case previousTrack
    case shuffle
    case repeatMode

    var titleKey: String {
        switch self {
        case .nothing: return "player_gesture_action_nothing"
        case .seekBack: return "player_gesture_action_seek_back"
        case .seekForward: return "player_gesture_action_seek_forward"
        case .playPause: return "player_gesture_action_play_pause"
        case .nextTrack: return "player_gesture_action_next"
        case .previousTrack: return "player_gesture_action_previous"
        case .shuffle: return "player_gesture_action_shuffle"
        case .repeatMode: return "player_gesture_action_repeat"
        }
    }
}

enum PlayerGestureSplit: Int, CaseIterable, Hashable {
    case twoColumns = 0
    case threeColumns = 1
    case threeByThree = 2

    var columns: Int {
        switch self {
        case .twoColumns: return 2
        case .threeColumns, .threeByThree: return 3
        }
    }

    var rows: Int { self == .threeByThree ? 3 : 1 }
    var key: String { "\(columns)x\(rows)" }

    /// Short labels for the segmented control.
    var label: String {
        switch self {
        case .twoColumns: return "2×1"
        case .threeColumns: return "3×1"
        case .threeByThree: return "3×3"
        }
    }
}

/// Persistence and geometry for the player's double-tap grid.
enum PlayerGestureSettings {

    static let enabledKey = "playerGesturesEnabled"
    static let splitKey = "playerGesturesSplit"
    static let stepKey = "playerGesturesStep"
    static let zonesKey = "playerGesturesZones"

    static let ownedKeys = [enabledKey, splitKey, stepKey, zonesKey]
    static let stepChoices = [5, 10, 15, 30]

    static var isEnabled: Bool {
        get { UserDefaults.container.bool(forKey: enabledKey) }
        set { UserDefaults.container.set(newValue, forKey: enabledKey) }
    }

    static var split: PlayerGestureSplit {
        get {
            guard let raw = UserDefaults.container.object(forKey: splitKey) as? Int,
                  let value = PlayerGestureSplit(rawValue: raw) else { return .threeColumns }
            return value
        }
        set { UserDefaults.container.set(newValue.rawValue, forKey: splitKey) }
    }

    static var stepIndex: Int {
        get {
            let raw = UserDefaults.container.object(forKey: stepKey) as? Int ?? 1
            return min(max(raw, 0), stepChoices.count - 1)
        }
        set {
            let clamped = min(max(newValue, 0), stepChoices.count - 1)
            UserDefaults.container.set(clamped, forKey: stepKey)
        }
    }

    static var stepSeconds: Int { stepChoices[stepIndex] }

    /// One saved layout per split, so switching between them and back keeps both edits.
    private static func savedZones() -> [String: [Int]] {
        guard let stored = UserDefaults.container.dictionary(forKey: zonesKey) else { return [:] }
        var result: [String: [Int]] = [:]
        for (key, value) in stored {
            guard let raw = value as? [NSNumber] else { continue }
            result[key] = raw.map(\.intValue)
        }
        return result
    }

    static func defaultZones(for split: PlayerGestureSplit) -> [PlayerGestureAction] {
        var zones: [PlayerGestureAction] = []
        for _ in 0..<split.rows {
            for column in 0..<split.columns {
                if column == 0 {
                    zones.append(.seekBack)
                } else if split.columns == 3 && column == 1 {
                    zones.append(.playPause)
                } else {
                    zones.append(.seekForward)
                }
            }
        }
        return zones
    }

    static func zones() -> [PlayerGestureAction] {
        let layout = split
        let expected = layout.columns * layout.rows
        let stored = savedZones()
        let raw = stored[layout.key]
        guard let raw, raw.count == expected else {
            return defaultZones(for: layout)
        }
        let actions = raw.compactMap(PlayerGestureAction.init(rawValue:))
        return actions.count == expected ? actions : defaultZones(for: layout)
    }

    static func setZones(_ zones: [PlayerGestureAction]) {
        let layout = split
        guard zones.count == layout.columns * layout.rows else { return }
        var saved = savedZones()
        saved[layout.key] = zones.map(\.rawValue)
        UserDefaults.container.set(saved, forKey: zonesKey)
    }

    static func setZone(_ action: PlayerGestureAction, at index: Int) {
        var current = zones()
        guard current.indices.contains(index) else { return }
        current[index] = action
        setZones(current)
    }

    static func resetZones() {
        var saved = savedZones()
        saved.removeValue(forKey: split.key)
        UserDefaults.container.set(saved, forKey: zonesKey)
    }

    /// Cell index for a point in the host's visible bounds, or nil when outside.
    static func cell(at point: CGPoint, in size: CGSize) -> Int? {
        guard size.width > 0, size.height > 0 else { return nil }
        guard point.x >= 0, point.y >= 0, point.x <= size.width, point.y <= size.height else { return nil }
        let layout = split
        let column = min(max(Int(point.x / size.width * CGFloat(layout.columns)), 0), layout.columns - 1)
        let row = min(max(Int(point.y / size.height * CGFloat(layout.rows)), 0), layout.rows - 1)
        return row * layout.columns + column
    }
}

/// The player's double-tap gesture: attach a two-tap recognizer to the artwork list, turn its
/// cells into playback actions, and keep Spotify's single-tap recognizers waiting for it.
enum PlayerGestureZones {

    private static let hostClassName = "AccessibleCollectionView"
    private static let tiltSuppressionClassName = "_TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView"
    private static var tapKey: UInt8 = 0
    private static var seenKey: UInt8 = 0

    private static weak var lastHost: UIView?
    private static var tiltSuppressionInstalled = false
    private static var didLogTiltMissing = false
    private static var didLogHostMissing = false

    private final class GestureTarget: NSObject, UIGestureRecognizerDelegate {
        static let shared = GestureTarget()

        @objc func doubleTapped(_ recognizer: UITapGestureRecognizer) {
            guard PlayerGestureSettings.isEnabled, let host = recognizer.view else { return }
            let bounds = host.bounds
            let location = recognizer.location(in: host)
            let point = CGPoint(x: location.x - bounds.origin.x, y: location.y - bounds.origin.y)
            guard let index = PlayerGestureSettings.cell(at: point, in: bounds.size) else { return }
            let zones = PlayerGestureSettings.zones()
            guard zones.indices.contains(index) else { return }
            let action = zones[index]
            writeDebugLog(
                "[Gestures] double tap cell \(index) of \(zones.count) → \(action.titleKey)"
            )
            PlayerGestureZones.performAction(action, from: host)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldReceive touch: UITouch
        ) -> Bool {
            var node: UIView? = touch.view
            while let current = node {
                if current is UIControl { return false }
                if let identifier = current.accessibilityIdentifier, !identifier.isEmpty {
                    if identifier.contains("Components.UI.ShuffleButton")
                        || identifier.contains("Nowplaying-RepeatButton")
                        || identifier.contains("ProgressBar")
                        || identifier.contains("eevee-") {
                        return false
                    }
                }
                node = current.superview
            }
            return true
        }
    }

    static func hostDidLayOut(_ host: UIView) {
        lastHost = host
        installTiltSuppressionIfNeeded()
        guard PlayerGestureSettings.isEnabled else { return }
        attach(to: host)
    }

    /// Called from the settings toggle so a player already on screen picks the change up.
    static func reapply() {
        installTiltSuppressionIfNeeded()
        guard PlayerGestureSettings.isEnabled else { return }
        if let host = lastHost, host.window != nil {
            attach(to: host)
            return
        }
        guard let window = keyWindow,
              let host = eeveeFindView(window, classNameContains: hostClassName) else { return }
        attach(to: host)
    }

    private static func attach(to host: UIView) {
        let tap: UITapGestureRecognizer
        if let existing = objc_getAssociatedObject(host, &tapKey) as? UITapGestureRecognizer {
            tap = existing
        } else {
            tap = UITapGestureRecognizer(target: GestureTarget.shared, action: #selector(GestureTarget.doubleTapped(_:)))
            tap.numberOfTapsRequired = 2
            tap.delegate = GestureTarget.shared
            host.addGestureRecognizer(tap)
            objc_setAssociatedObject(host, &tapKey, tap, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }

        // Spotify adds its single-tap recognizers as player controllers load; re-run when the
        // count above the artwork changes.
        var count = 0
        var view: UIView? = host
        while let current = view {
            count += current.gestureRecognizers?.count ?? 0
            view = current.superview
        }
        let seen = objc_getAssociatedObject(host, &seenKey) as? NSNumber
        if seen?.intValue == count { return }
        objc_setAssociatedObject(host, &seenKey, NSNumber(value: count), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        var ancestor: UIView? = host
        while let current = ancestor {
            for other in current.gestureRecognizers ?? [] {
                guard let single = other as? UITapGestureRecognizer,
                      single !== tap,
                      single.numberOfTapsRequired == 1 else { continue }
                single.require(toFail: tap)
            }
            ancestor = current.superview
        }
    }

    /// Suppress Spotify's tap-to-tilt on the cover while the zones are on; otherwise the first
    /// tap of a double tap would take the page into tilt mode.
    static func installTiltSuppressionIfNeeded() {
        guard !tiltSuppressionInstalled else { return }
        guard let cls = NSClassFromString(tiltSuppressionClassName),
              let method = class_getInstanceMethod(cls, Selector(("handleTap"))) else {
            if !didLogTiltMissing {
                didLogTiltMissing = true
                writeDebugLog("[Gestures] \(tiltSuppressionClassName) handleTap not found — single-tap tilt is left as is")
            }
            return
        }
        let original = method_getImplementation(method)
        typealias OriginalHandleTap = @convention(c) (AnyObject, Selector) -> Void
        let block: @convention(block) (AnyObject) -> Void = { object in
            if PlayerGestureSettings.isEnabled { return }
            let call = unsafeBitCast(original, to: OriginalHandleTap.self)
            call(object, Selector(("handleTap")))
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
        tiltSuppressionInstalled = true
        writeDebugLog("[Gestures] tilt tap yields while the double-tap zones are on")
    }

    fileprivate static func performAction(_ action: PlayerGestureAction, from host: UIView) {
        guard action != .nothing else { return }
        let didFire: Bool
        switch action {
        case .seekBack, .seekForward:
            guard let position = WordByWordPositionResolver.shared.currentPositionSeconds() else {
                writeDebugLog("[Gestures] seek skipped — no position source")
                return
            }
            let delta = Double(PlayerGestureSettings.stepSeconds)
            let target = max(0, position + (action == .seekBack ? -delta : delta))
            didFire = WordByWordSeeker.seek(toMs: Int((target * 1000).rounded()))
            writeDebugLog(
                String(
                    format: "[Gestures] seek %@%.0fs → %.1fs (from %.1fs), fired=%@",
                    action == .seekBack ? "-" : "+",
                    delta,
                    target,
                    position,
                    didFire ? "yes" : "no"
                )
            )
        case .playPause:
            didFire = WordByWordPlaybackControl.togglePlayPause()
            writeDebugLog("[Gestures] play/pause → fired=\(didFire)")
        case .nextTrack:
            didFire = WordByWordPlaybackControl.skipToNext()
            writeDebugLog("[Gestures] next → fired=\(didFire)")
        case .previousTrack:
            didFire = WordByWordPlaybackControl.skipToPrevious()
            writeDebugLog("[Gestures] previous → fired=\(didFire)")
        case .shuffle:
            didFire = fireControl("Components.UI.ShuffleButton", from: host)
        case .repeatMode:
            didFire = fireControl("Nowplaying-RepeatButton", from: host)
        case .nothing:
            return
        }
        if didFire { HapticFeedback.tap() }
    }

    /// Fire Spotify's own shuffle / repeat control on the player page.
    ///
    /// The iOS 27 transport buttons are `EncoreButton`s: their action is a `UIAction` or a
    /// self-drawn touch and `allTargets` is often empty, so `eeveeFire` alone returns nil and
    /// nothing happens — the same reason the page header's shuffle goes through
    /// `eeveeActivate` first. Try that, then `eeveeFire`'s gesture / ancestor paths, then a raw
    /// down + up on the nearest `UIControl` (the transport buttons only react after a down event).
    @discardableResult
    private static func fireControl(_ identifier: String, from host: UIView) -> Bool {
        let root = playerPageRoot(of: host) ?? keyWindow
        guard let root, let control = eeveeFindView(root, identifier: identifier) else {
            writeDebugLog("[Gestures] \(identifier) not found on the player page")
            return false
        }
        let kind = NSStringFromClass(type(of: control))
        if let path = eeveeActivate(control) {
            writeDebugLog("[Gestures] \(identifier) (\(kind)) → \(path)")
            if !path.hasSuffix("(false)") { return true }
        }
        if let path = eeveeFire(control) {
            writeDebugLog("[Gestures] \(identifier) (\(kind)) → \(path)")
            return true
        }
        if let path = sendPress(toNearestControlIn: control) {
            writeDebugLog("[Gestures] \(identifier) (\(kind)) → \(path)")
            return true
        }
        writeDebugLog("[Gestures] \(identifier) (\(kind)) → every forwarding path failed")
        return false
    }

    /// `sendActions(.touchDown)` then `.touchUpInside` on the first `UIControl` in the subtree.
    private static func sendPress(toNearestControlIn root: UIView) -> String? {
        var queue: [UIView] = [root]
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let control = view as? UIControl {
                control.sendActions(for: .touchDown)
                control.sendActions(for: .touchUpInside)
                return "sendActions(\(NSStringFromClass(type(of: control))))"
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// The visible player page that owns `host`: its nearest ancestor carrying the stable
    /// `SPTNowPlayingView` id. The first responder VC's view can be a pager child or a cell
    /// whose subtree only holds the artwork list, so the transport buttons were never found.
    private static func playerPageRoot(of view: UIView) -> UIView? {
        var node: UIView? = view
        while let current = node {
            if current.accessibilityIdentifier == "SPTNowPlayingView" { return current }
            node = current.superview
        }
        return keyWindow
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
    }

    static func reportMissingHostOnce() {
        guard !didLogHostMissing else { return }
        didLogHostMissing = true
        writeDebugLog("[Gestures] no \(hostClassName) on the player page — double-tap zones stay inactive")
    }
}
