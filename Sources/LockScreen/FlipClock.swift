import SwiftUI

/// A split-flap clock: one dark tile for the hours and one for the minutes, each cut by a thin split line.
/// When a number changes, the top half of the old value folds down and the new value's bottom half falls into place.
struct FlipClock: View {
    let use24h: Bool
    /// Digit color; nil keeps a soft white.
    var color: Color? = nil
    /// Height of one tile. Sized by the caller from the real canvas, so it fits the screen, the Customizer preview and thumbnails alike.
    let tileHeight: CGFloat

    private static let aspect: CGFloat = 0.95   // tile width relative to its height

    /// The largest tile that fits: bounded by a share of the height (room for the widgets) and by the width of both tiles.
    static func tileHeight(canvas: CGSize, inset: CGFloat = 0, busy: Bool, scale: Double) -> CGFloat {
        let size = canvas.width > 0 && canvas.height > 0 ? canvas : CGSize(width: 1512, height: 982)
        let byHeight = (size.height - inset) * 0.38
        let byWidth = size.width * 0.86 / (2 * aspect + 0.07)
        let h = min(byHeight, byWidth) * (busy ? 0.72 : 1) * scale
        return max(40, min(h, byWidth * 1.05))
    }

    var body: some View {
        // Wakes exactly on the minute, so the flip lands when the time changes instead of up to a second late.
        TimelineView(.everyMinute) { ctx in
            let t = Self.parts(ctx.date, use24h: use24h)
            HStack(spacing: tileHeight * 0.07) {
                FlipTile(text: t.hour, height: tileHeight, color: color, marker: use24h ? nil : t.period)
                FlipTile(text: t.minute, height: tileHeight, color: color, marker: nil)
            }
        }
    }

    private static func parts(_ d: Date, use24h: Bool) -> (hour: String, minute: String, period: String) {
        let f = DateFormatter()
        f.dateFormat = use24h ? "HH" : "h"
        let hour = f.string(from: d)
        f.dateFormat = "mm"
        let minute = f.string(from: d)
        f.dateFormat = "a"
        return (hour, minute, f.string(from: d).uppercased())
    }
}

/// Holds the old and new value across a flip and drives the animation; the drawing itself is `FlipCard`.
private struct FlipTile: View {
    let text: String
    let height: CGFloat
    let color: Color?
    let marker: String?

    @Environment(\.stillPreview) private var still
    @State private var old: String
    @State private var new: String
    /// 0 at rest (old == new), 1 when the flip has finished.
    @State private var phase: Double = 0

    init(text: String, height: CGFloat, color: Color?, marker: String?) {
        self.text = text; self.height = height; self.color = color; self.marker = marker
        _old = State(initialValue: text)
        _new = State(initialValue: text)
    }

    var body: some View {
        FlipCard(old: old, new: new, phase: phase, h: height, color: color ?? Color(white: 0.93))
            .overlay(alignment: .topLeading) {
                // Outside the flaps: the AM/PM marker stays put while the digits turn.
                if let marker {
                    Text(marker)
                        .font(.system(size: height * 0.075, weight: .bold, design: .rounded))
                        .foregroundStyle((color ?? Color(white: 0.93)).opacity(0.5))
                        .padding(height * 0.07)
                }
            }
            .onChange(of: text) { _, t in
                guard t != new else { return }
                // Thumbnails and snapshots are drawn statically; an animation would never finish there.
                guard !still else { old = t; new = t; phase = 0; return }
                new = t
                withAnimation(.easeInOut(duration: 0.56), completionCriteria: .logicallyComplete) {
                    phase = 1
                } completion: {
                    // Fully flipped looks identical to a resting tile showing `new`, so reset without a visible change.
                    old = new; phase = 0
                }
            }
    }
}

private struct FlipCard: View, Animatable {
    let old: String
    let new: String
    var phase: Double
    let h: CGFloat
    let color: Color

    var animatableData: Double { get { phase } set { phase = newValue } }
    private var w: CGFloat { h * 0.95 }
    private var radius: CGFloat { h * 0.1 }

    var body: some View {
        // First half of the flip folds the old top away, the second half drops the new bottom into place.
        let fold = min(1, phase * 2), drop = max(0, phase * 2 - 1)
        VStack(spacing: 0) {
            half(new, top: true)
            half(old, top: false)
        }
        .overlay(alignment: .top) {
            if fold < 1 && phase > 0 {
                half(old, top: true)
                    .overlay(Color.black.opacity(0.55 * fold).clipShape(shape(top: true)))
                    .rotation3DEffect(.degrees(-90 * fold), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.5)
            }
        }
        .overlay(alignment: .bottom) {
            if phase > 0.5 {
                half(new, top: false)
                    .overlay(Color.black.opacity(0.55 * (1 - drop)).clipShape(shape(top: false)))
                    .rotation3DEffect(.degrees(90 * (1 - drop)), axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.5)
            }
        }
        .overlay {
            // The seam where the two halves meet.
            Rectangle().fill(Color.black).frame(height: max(1.5, h * 0.014))
        }
        .frame(width: w, height: h)
    }

    private func shape(top: Bool) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: top ? radius : 0, bottomLeadingRadius: top ? 0 : radius,
                               bottomTrailingRadius: top ? 0 : radius, topTrailingRadius: top ? radius : 0, style: .continuous)
    }

    /// One half of the tile: the full number, cut off at the split line.
    private func half(_ s: String, top: Bool) -> some View {
        Text(s)
            .font(.system(size: h * 0.64, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(width: w, height: h)
            .frame(width: w, height: h / 2, alignment: top ? .top : .bottom)
            .clipped()
            .background(shape(top: top).fill(Color(white: top ? 0.15 : 0.12)))
    }
}
