import Foundation
import Orion
import UIKit

struct PlayerGestureZonesGroup: HookGroup {}

/// The artwork list of the player page. Its controls are sibling views rather than children, so a
/// double tap that reaches this list lands on the artwork or the free area around it.
class NowPlayingArtworkListHook: ClassHook<UIView> {
    typealias Group = PlayerGestureZonesGroup
    static let targetName = "_TtC35NowPlaying_ContentLayerPlatformImpl24AccessibleCollectionView"

    func layoutSubviews() {
        orig.layoutSubviews()
        let list = self.target
        onMainThreadSync { PlayerGestureZones.hostDidLayOut(list) }
    }
}

func activatePlayerGestureZones() {
    guard NSClassFromString(NowPlayingArtworkListHook.targetName) != nil else {
        PlayerGestureZones.reportMissingHostOnce()
        return
    }
    PlayerGestureZones.installTiltSuppressionIfNeeded()
    PlayerGestureZonesGroup().activate()
    writeDebugLog("[Gestures] double-tap zones armed on \(NowPlayingArtworkListHook.targetName)")
}
