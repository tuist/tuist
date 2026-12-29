import SwiftUI

/// Indeterminate activity: a gust travelling along Luft's looped stroke. The
/// adjacent status text describes the current work; Reduce Motion holds it still.
struct WorkingIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        #if os(macOS)
            // The Mac shows activity with the system spinner, as in Mail and Xcode.
            ProgressView().controlSize(.small).accessibilityHidden(true)
        #else
            gust
        #endif
    }

    @ViewBuilder private var gust: some View {
        let paused = reduceMotion || scenePhase != .active
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: paused)) { context in
            let style = StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
            ZStack {
                LuftStroke().stroke(Noora.primary.opacity(paused ? 0.9 : 0.18), style: style)
                if !paused {
                    let head = Self.head(context.date)
                    LuftStroke()
                        .trim(from: max(0, head - 0.4), to: min(1, head))
                        .stroke(Noora.primary, style: style)
                }
            }
        }
        .frame(width: 26, height: 14)
        .accessibilityHidden(true)
    }

    /// Where the gust's leading edge is, past the end so its tail leaves too.
    private static func head(_ date: Date) -> Double {
        let period = 1.6
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        // Ease in and out, so the gust gathers and settles like a breath.
        let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
        return eased * 1.4
    }
}
