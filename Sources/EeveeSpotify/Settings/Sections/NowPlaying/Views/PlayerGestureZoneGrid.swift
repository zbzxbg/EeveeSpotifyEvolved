import SwiftUI

/// The editable double-tap grid. Tapping a cell opens the action list for that cell.
struct PlayerGestureZoneGrid: View {
    let split: PlayerGestureSplit
    let stepSeconds: Int
    @Binding var zones: [PlayerGestureAction]

    var body: some View {
        let count = split.columns * split.rows
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: split.columns)
        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Menu {
                    ForEach(PlayerGestureAction.allCases, id: \.self) { action in
                        Button(action.titleKey.localized) {
                            guard index < zones.count else { return }
                            zones[index] = action
                        }
                    }
                } label: {
                    Text(label(for: index))
                        .font(.footnote.weight(.medium))
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .padding(.horizontal, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.secondary.opacity(0.45), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }

    private func label(for index: Int) -> String {
        guard index < zones.count else { return "" }
        let action = zones[index]
        switch action {
        case .seekBack:
            return "−\(stepSeconds)s"
        case .seekForward:
            return "+\(stepSeconds)s"
        default:
            return action.titleKey.localized
        }
    }
}
