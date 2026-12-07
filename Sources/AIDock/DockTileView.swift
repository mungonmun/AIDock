import AIDockCore
import SwiftUI

/// Dock icon content: a ring on a dark background showing the remaining allowance.
/// Drawn for a 128 pt canvas; leaves margins at the edges like the macOS icon grid.
struct DockTileView: View {
    static let canvas: CGFloat = 128

    let state: TileState
    var showsText = true

    private var ringColor: Color {
        switch state.level {
        case .normal: Color(red: 0.30, green: 0.85, blue: 0.45)
        case .warning: Color(red: 1.00, green: 0.75, blue: 0.20)
        case .critical: Color(red: 1.00, green: 0.33, blue: 0.30)
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 23, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color(white: 0.24), Color(white: 0.09)],
                    startPoint: .top,
                    endPoint: .bottom
                ))
            Circle()
                .stroke(Color.white.opacity(0.16), lineWidth: 10)
                .padding(18)
            if let remaining = state.remainingFraction {
                Circle()
                    .trim(from: 0, to: max(0.001, remaining))
                    .stroke(ringColor, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(18)
            }
            if showsText {
                Text(state.remainingPercentText ?? "–")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .frame(width: 52)
            }
        }
        .frame(width: 104, height: 104)
        .padding(12)
        .frame(width: Self.canvas, height: Self.canvas)
    }
}
