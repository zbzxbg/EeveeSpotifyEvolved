import UIKit
import Orion

class UITableViewHook: ClassHook<UITableView> {
    typealias Group = BaseLyricsGroup
    
    func scrollToRowAtIndexPath(
        _ indexPath: NSIndexPath,
        atScrollPosition scrollPosition: UITableView.ScrollPosition,
        animated: Bool
    ) {
        let section = indexPath.section
        let row = indexPath.row
        guard section >= 0,
              section < target.numberOfSections,
              row >= 0,
              row < target.numberOfRows(inSection: section) else {
            writeDebugLog("[Lyrics] Skip scrollToRow (section \(section), row \(row) out of range) — crash fix")
            return
        }
        
        orig.scrollToRowAtIndexPath(
            indexPath,
            atScrollPosition: scrollPosition,
            animated: animated
        )
    }
}
