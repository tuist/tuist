import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

/// Draws the server's document. Every word, phase, symbol and tint comes from
/// it; this file only decides layout and how changes between pushes animate.
enum LuftActivityStyle {
    /// The fixed palette the server's `tint` names. Unknown names stay neutral.
    static func color(_ name: String) -> Color {
        switch name {
        case "blue": .blue
        case "purple": .purple
        case "orange": .orange
        case "yellow": .yellow
        case "green": .green
        case "red": .red
        case "teal": .teal
        default: .gray
        }
    }

    /// Noora's primary, the app's accent.
    static let accent = Color(red: 0x73 / 255, green: 0x39 / 255, blue: 0xFF / 255)

    /// An SF Symbol the server named, or a neutral one this OS doesn't have.
    static func symbol(_ name: String) -> String {
        UIImage(systemName: name) == nil ? "circle.dashed" : name
    }
}

struct LuftActivityIcon: View {
    let symbol: String
    let tint: String
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: LuftActivityStyle.symbol(symbol))
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(LuftActivityStyle.color(tint))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Luft's stroke, the app icon's gesture, in its accent.
struct LuftActivityMark: View {
    var width: CGFloat = 22

    var body: some View {
        LuftStroke()
            .stroke(LuftActivityStyle.accent, style: StrokeStyle(lineWidth: width / 11, lineCap: .round, lineJoin: .round))
            .frame(width: width, height: width * 0.54)
            .accessibilityHidden(true)
    }
}

struct LuftActivityProgress: View {
    let progress: LuftActivityAttributes.ContentState.Progress?
    let stale: Bool

    var body: some View {
        // A build's timer also carries `done` of `total` targets, which
        // widgets that predate it ignore and keep counting time.
        if let progress, progress.kind == "timer", let done = progress.done, let total = progress.total, total > 0, !stale {
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(done)/\(total)")
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(done)))
                ProgressView(value: Double(min(done, total)), total: Double(total))
                    .frame(width: 48)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(done) of \(total) targets")
        } else if let progress, progress.kind == "timer", let start = progress.startedAt, !stale {
            Text(timerInterval: Date(timeIntervalSince1970: start)...Date.distantFuture, countsDown: false)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 56, alignment: .trailing)
                .accessibilityLabel("Elapsed time")
        } else if let progress, progress.kind == "steps", let done = progress.done, done > 0 {
            Text("\(done) \(done == 1 ? "step" : "steps")")
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(done)))
        }
    }
}

/// Lock Screen artwork for the phase the server already selected.
private struct Windline: View {
    let phase: String
    let symbol: String
    let tint: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            switch phase {
            case "done":
                stroke(colorScheme == .dark ? Color(red: 0.69, green: 0.93, blue: 0.80) : Color(red: 0.10, green: 0.47, blue: 0.33)) { path in
                    path.move(to: CGPoint(x: 8, y: 41))
                    path.addCurve(to: CGPoint(x: 45, y: 52), control1: CGPoint(x: 25, y: 39), control2: CGPoint(x: 35, y: 43))
                    path.addCurve(to: CGPoint(x: 57, y: 50), control1: CGPoint(x: 49, y: 56), control2: CGPoint(x: 53, y: 54))
                    path.addCurve(to: CGPoint(x: 92, y: 16), control1: CGPoint(x: 69, y: 38), control2: CGPoint(x: 78, y: 27))
                }
            case "needs_you":
                stroke(colorScheme == .dark ? Color(red: 1, green: 0.83, blue: 0.60) : Color(red: 0.58, green: 0.36, blue: 0.08)) { path in
                    path.move(to: CGPoint(x: 8, y: 53))
                    path.addCurve(to: CGPoint(x: 49, y: 33), control1: CGPoint(x: 30, y: 52), control2: CGPoint(x: 39, y: 45))
                    path.addCurve(to: CGPoint(x: 90, y: 19), control1: CGPoint(x: 58, y: 21), control2: CGPoint(x: 70, y: 19))
                    path.move(to: CGPoint(x: 75, y: 9))
                    path.addLines([CGPoint(x: 90, y: 19), CGPoint(x: 77, y: 31)])
                }
            case "waiting", "thinking", "exploring", "editing", "running", "building", "testing", "working", "shipping":
                LuftStroke()
                    .stroke(colorScheme == .dark ? Color(red: 0.82, green: 0.68, blue: 1) : LuftActivityStyle.accent,
                            style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .frame(width: 52, height: 28)
            default:
                LuftActivityIcon(symbol: symbol, tint: tint)
            }
        }
        .frame(width: 60, height: 40)
        .accessibilityHidden(true)
    }

    private func stroke(_ color: Color, draw: (inout Path) -> Void) -> some View {
        Path(draw)
            .applying(CGAffineTransform(scaleX: 0.6, y: 0.6))
            .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
    }
}

private struct LuftActivityThreadRow: View {
    let thread: LuftActivityAttributes.ContentState.Thread
    let stale: Bool
    let compact: Bool
    let canOpen: Bool

    var body: some View {
        HStack(spacing: 10) {
            if compact {
                LuftActivityIcon(symbol: thread.symbol, tint: thread.tint, size: 32)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(thread.headline)
                    .font(compact ? .subheadline.weight(.semibold) : .headline)
                    .lineLimit(compact ? 1 : 2)
                    .privacySensitive()
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(thread.detail)
                        .lineLimit(compact ? 1 : 2)
                        .contentTransition(.interpolate)
                    // Build and step counts already appear in the detail line.
                    if !compact, !stale, let progress = thread.progress, progress.kind == "timer", progress.total == nil {
                        LuftActivityProgress(progress: progress, stale: false)
                    }
                }
                .font(compact ? .caption : .subheadline)
                .foregroundStyle(.secondary)
                if !compact, canOpen, thread.phase == "needs_you" {
                    HStack(spacing: 4) {
                        Text("Open thread")
                        Image(systemName: "chevron.forward").imageScale(.small).accessibilityHidden(true)
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !compact {
                Windline(phase: thread.phase, symbol: thread.symbol, tint: thread.tint)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The Lock Screen and banner presentation.
struct LuftActivityView: View {
    let attributes: LuftActivityAttributes
    let state: LuftActivityAttributes.ContentState
    let stale: Bool
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var backgroundTint: Color? {
        if #available(iOS 26, *), !reduceTransparency {
            return .clear
        }
        return nil
    }

    private var visible: [LuftActivityAttributes.ContentState.Thread] {
        Array(state.threads.prefix(textSize.isAccessibilitySize ? 1 : 3))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if !state.supported || visible.count != 1 {
                    LuftActivityMark(width: 20)
                }
                Text("Luft").font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if stale {
                    Label("Updates paused", systemImage: "wifi.slash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if state.supported, state.threads.count > 1 {
                    Text(state.summary.headline)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
            if !state.supported {
                Text(state.fallback).font(.subheadline).privacySensitive()
            } else if visible.isEmpty {
                Text(state.summary.headline).font(.headline)
            } else {
                ForEach(visible) { thread in
                    row(thread)
                        .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .activityBackgroundTint(backgroundTint)
    }

    @ViewBuilder
    private func row(_ thread: LuftActivityAttributes.ContentState.Thread) -> some View {
        let url = attributes.url(for: thread)
        let content = LuftActivityThreadRow(thread: thread, stale: stale, compact: visible.count > 1, canOpen: url != nil)
        HStack(spacing: 8) {
            if let url {
                Link(destination: url) { content }
                    .buttonStyle(.plain)
            } else {
                content
            }
            if let snooze = attributes.snoozeURL(for: thread) {
                LuftActivitySnoozeLink(url: snooze, hitSize: 44)
            }
        }
    }
}

/// Opens Luft's snooze choices for a thread. The extension only draws, so
/// the app does the snoozing.
struct LuftActivitySnoozeLink: View {
    let url: URL
    var size: CGFloat = 30
    var hitSize: CGFloat? = nil

    var body: some View {
        Link(destination: url) {
            Image(systemName: "moon.zzz")
                .font(.system(size: size * 0.45, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(.white.opacity(0.1), in: Circle())
                .frame(minWidth: hitSize, minHeight: hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Snooze")
    }
}

/// The Dynamic Island's expanded presentation, below its leading and trailing regions.
struct LuftActivityIslandDetail: View {
    let attributes: LuftActivityAttributes
    let state: LuftActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let lead = state.threads.first, state.supported {
                Text(lead.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentTransition(.interpolate)
                HStack(spacing: 6) {
                    if let snooze = attributes.snoozeURL(for: lead) {
                        LuftActivitySnoozeLink(url: snooze, size: 24)
                    }
                    Text(state.summary.headline)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                    Spacer(minLength: 4)
                    ForEach(state.threads.dropFirst()) { thread in
                        LuftActivityIcon(symbol: thread.symbol, tint: thread.tint, size: 18)
                    }
                }
            } else {
                Text(state.fallback).font(.caption).privacySensitive()
            }
        }
    }
}
