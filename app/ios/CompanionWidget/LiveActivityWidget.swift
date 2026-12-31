import ActivityKit
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

/// Workspace Pilot flagship minimalist Dynamic Island & Lock Screen Live Activity.
/// Features the Option B monoline seated cat emblem, live stage progress bar,
/// monospaced elapsed clock, and one-tap stop control in a calm neutral palette.
@available(iOS 16.2, *)
#if WORKSPACE_PILOT_NATIVE
@main
#endif
struct DSHLiveActivityWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: DSHLiveAttributes.self) { context in
      LiveLockScreen(state: context.state, stale: context.isStale)
        .widgetURL(context.state.url)
    } dynamicIsland: { context in
      let state = context.state
      let stale = context.isStale
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          LiveEmblemBadge(state: state, size: 38, dark: true)
            .padding(.leading, 4)
            .padding(.top, 2)
        }
        DynamicIslandExpandedRegion(.trailing) {
          LiveClock(state: state, stale: stale, dark: true, size: 15, compact: false)
            .padding(.trailing, 4)
            .padding(.top, 8)
        }
        DynamicIslandExpandedRegion(.center) {
          VStack(alignment: .leading, spacing: 2) {
            Text(state.title.isEmpty ? state.chip : state.title)
              .font(.system(size: 14, weight: .semibold))
              .foregroundStyle(Color.white)
            Text(stale ? state.staleLabel : state.text)
              .font(.system(size: 12))
              .foregroundStyle(Color.white.opacity(0.68))
          }
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(spacing: 8) {
            if let value = state.progress, state.running {
              ProgressView(value: min(1.0, max(0.0, value)))
                .progressViewStyle(.linear)
                .tint(LiveTone.color(state, dark: true))
                .padding(.horizontal, 4)
            }
            if state.running && state.canStop {
              HStack {
                if let value = state.progress {
                  Text("\(Int((min(1.0, max(0.0, value)) * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.65))
                    .padding(.leading, 4)
                }
                Spacer(minLength: 0)
                LiveStop(state: state, dark: true)
              }
            }
          }
          .padding(.top, 4)
        }
      } compactLeading: {
        LivePet(state: state, height: 20, maxWidth: 24, dark: true)
      } compactTrailing: {
        LiveCompactStatus(state: state, stale: stale)
      } minimal: {
        LiveMinimal(state: state)
      }
      .widgetURL(state.url)
      .keylineTint(LiveTone.color(state, dark: true).opacity(0.7))
    }
  }
}

// MARK: - Palette & Symbols

@available(iOS 16.2, *)
private enum LiveTone {
  static func color(_ state: DSHLiveAttributes.ContentState, dark: Bool) -> Color {
    switch state.kind {
    case "waiting":
      return dark ? Color(red: 0.96, green: 0.78, blue: 0.48) : Color(red: 0.72, green: 0.46, blue: 0.08)
    case "failed":
      return dark ? Color(red: 0.95, green: 0.56, blue: 0.56) : Color(red: 0.74, green: 0.22, blue: 0.22)
    case "done":
      return dark ? Color(red: 0.62, green: 0.90, blue: 0.70) : Color(red: 0.14, green: 0.52, blue: 0.28)
    case "listening":
      return dark ? Color(red: 0.37, green: 0.65, blue: 1.0) : Color(red: 0.16, green: 0.45, blue: 0.96)
    default:
      return argb(dark ? state.tintDark : state.tint)
    }
  }

  static func symbol(_ state: DSHLiveAttributes.ContentState) -> String? {
    switch state.kind {
    case "waiting": return "hand.raised.fill"
    case "done": return "checkmark"
    case "failed": return "exclamationmark"
    case "listening": return "waveform"
    default: return nil
    }
  }

  private static func argb(_ value: UInt32) -> Color {
    Color(red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255,
      blue: Double(value & 0xff) / 255)
  }
}

// MARK: - Minimalist Monoline Cat Emblem (matches Option B App Icon)

@available(iOS 16.2, *)
private struct WorkspacePilotCatIslandMark: View {
  let color: Color

  var body: some View {
    Canvas { context, size in
      let s = min(size.width, size.height) / 108.0
      var p = Path()
      // Ears, head, seated torso, soft base
      p.move(to: CGPoint(x: 31 * s, y: 41 * s))
      p.addLine(to: CGPoint(x: 35 * s, y: 19 * s))
      p.addLine(to: CGPoint(x: 48 * s, y: 31 * s))
      p.addCurve(to: CGPoint(x: 60 * s, y: 31 * s),
                 control1: CGPoint(x: 52 * s, y: 30 * s),
                 control2: CGPoint(x: 56 * s, y: 30 * s))
      p.addLine(to: CGPoint(x: 73 * s, y: 19 * s))
      p.addLine(to: CGPoint(x: 77 * s, y: 41 * s))
      p.addCurve(to: CGPoint(x: 80 * s, y: 61 * s),
                 control1: CGPoint(x: 81 * s, y: 47 * s),
                 control2: CGPoint(x: 82 * s, y: 54 * s))
      p.addCurve(to: CGPoint(x: 63 * s, y: 91 * s),
                 control1: CGPoint(x: 82 * s, y: 74 * s),
                 control2: CGPoint(x: 76 * s, y: 89 * s))
      p.addLine(to: CGPoint(x: 44 * s, y: 91 * s))
      p.addCurve(to: CGPoint(x: 29 * s, y: 61 * s),
                 control1: CGPoint(x: 32 * s, y: 89 * s),
                 control2: CGPoint(x: 27 * s, y: 74 * s))
      p.addCurve(to: CGPoint(x: 31 * s, y: 41 * s),
                 control1: CGPoint(x: 27 * s, y: 54 * s),
                 control2: CGPoint(x: 28 * s, y: 47 * s))
      p.closeSubpath()

      context.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 6.2 * s, lineCap: .round, lineJoin: .round))

      var eyes = Path()
      eyes.move(to: CGPoint(x: 41 * s, y: 49 * s))
      eyes.addCurve(to: CGPoint(x: 50 * s, y: 49 * s),
                    control1: CGPoint(x: 43.5 * s, y: 53 * s),
                    control2: CGPoint(x: 47.5 * s, y: 53 * s))
      eyes.move(to: CGPoint(x: 58 * s, y: 49 * s))
      eyes.addCurve(to: CGPoint(x: 67 * s, y: 49 * s),
                    control1: CGPoint(x: 60.5 * s, y: 53 * s),
                    control2: CGPoint(x: 64.5 * s, y: 53 * s))
      context.stroke(eyes, with: .color(color), style: StrokeStyle(lineWidth: 5.2 * s, lineCap: .round))

      var tail = Path()
      tail.move(to: CGPoint(x: 76 * s, y: 84 * s))
      tail.addCurve(to: CGPoint(x: 83 * s, y: 60 * s),
                    control1: CGPoint(x: 88 * s, y: 80 * s),
                    control2: CGPoint(x: 90 * s, y: 67 * s))
      context.stroke(tail, with: .color(color), style: StrokeStyle(lineWidth: 5.6 * s, lineCap: .round))
    }
    .accessibilityHidden(true)
  }
}

@available(iOS 16.2, *)
private struct LiveEmblemBadge: View {
  let state: DSHLiveAttributes.ContentState
  let size: CGFloat
  let dark: Bool

  var body: some View {
    ZStack {
      Circle()
        .fill(dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
        .frame(width: size, height: size)
      LivePet(state: state, height: size * 0.66, maxWidth: size * 0.66, dark: dark)
    }
  }
}

@available(iOS 16.2, *)
private struct LivePet: View {
  let state: DSHLiveAttributes.ContentState
  let height: CGFloat
  let maxWidth: CGFloat
  var dark = true
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    if let key = state.art, let data = LiveArtStore.load(key), let image = UIImage(data: data) {
      Image(uiImage: image)
        .resizable()
        .interpolation(state.pixelArt ? .none : .high)
        .aspectRatio(contentMode: .fit)
        .frame(maxWidth: maxWidth, maxHeight: height)
        .accessibilityHidden(true)
    } else {
      WorkspacePilotCatIslandMark(color: LiveTone.color(state, dark: dark || scheme == .dark))
        .frame(width: height, height: height)
    }
  }
}

@available(iOS 16.2, *)
private struct LiveClock: View {
  let state: DSHLiveAttributes.ContentState
  let stale: Bool
  let dark: Bool
  let size: CGFloat
  let compact: Bool

  var body: some View {
    Group {
      if stale && state.running {
        Image(systemName: "pause.fill")
          .font(.system(size: size * 0.72, weight: .semibold))
          .accessibilityLabel(state.staleLabel)
      } else if let since = state.since, let until = state.until, since < until {
        Text(timerInterval: since...until, pauseTime: until, countsDown: false, showsHours: !compact)
      } else if let since = state.since, state.running, since < Date.distantFuture {
        Text(timerInterval: since...Date.distantFuture, countsDown: false, showsHours: !compact)
      } else if let symbol = LiveTone.symbol(state) {
        Image(systemName: symbol)
      }
    }
    .font(.system(size: size, weight: .medium, design: .rounded))
    .monospacedDigit()
    .multilineTextAlignment(.trailing)
    .foregroundStyle(LiveTone.color(state, dark: dark))
    .opacity(stale ? 0.45 : 1)
    .lineLimit(1)
  }
}

@available(iOS 16.2, *)
private struct LiveCompactStatus: View {
  let state: DSHLiveAttributes.ContentState
  let stale: Bool

  var body: some View {
    if stale && state.running {
      Image(systemName: "pause.fill")
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.6))
        .accessibilityLabel(state.staleLabel)
    } else if state.kind == "waiting" {
      Text(state.chip)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(LiveTone.color(state, dark: true))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: 50, alignment: .trailing)
    } else if state.running, let progress = state.progress {
      ZStack {
        Circle()
          .stroke(Color.white.opacity(0.18), lineWidth: 2.2)
        Circle()
          .trim(from: 0, to: CGFloat(min(1.0, max(0.06, progress))))
          .stroke(LiveTone.color(state, dark: true), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
          .rotationEffect(.degrees(-90))
      }
      .frame(width: 16, height: 16)
      .accessibilityLabel("\(Int((progress * 100).rounded()))%")
    } else {
      LiveClock(state: state, stale: false, dark: true, size: 12, compact: true)
        .frame(width: 40, alignment: .trailing)
        .accessibilityLabel(state.chip)
    }
  }
}

@available(iOS 16.2, *)
private struct LiveMinimal: View {
  let state: DSHLiveAttributes.ContentState

  var body: some View {
    LivePet(state: state, height: 19, maxWidth: 22, dark: true)
      .overlay(alignment: .topTrailing) {
        if state.kind == "waiting" || state.kind == "failed" || state.kind == "done" {
          Circle()
            .fill(LiveTone.color(state, dark: true))
            .frame(width: 5.5, height: 5.5)
            .offset(x: 2, y: -1)
        }
      }
      .accessibilityLabel(state.chip)
  }
}

@available(iOS 16.2, *)
private struct LiveStop: View {
  let state: DSHLiveAttributes.ContentState
  let dark: Bool

  var body: some View {
    if #available(iOS 17.0, *) {
      Button(intent: DSHLiveStopIntent(host: state.host, session: state.session)) {
        Label(state.stopLabel, systemImage: "stop.fill")
          .labelStyle(.titleAndIcon)
          .font(.system(size: 12, weight: .semibold))
          .padding(.horizontal, 12)
          .padding(.vertical, 5)
          .background(Capsule().fill(dark ? Color.white.opacity(0.14) : Color.primary.opacity(0.08)))
      }
      .buttonStyle(.plain)
      .foregroundStyle(dark ? Color.white.opacity(0.92) : Color.primary)
    }
  }
}

@available(iOS 16.2, *)
private struct LiveLockScreen: View {
  let state: DSHLiveAttributes.ContentState
  let stale: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    VStack(spacing: 10) {
      HStack(alignment: .center, spacing: 12) {
        LiveEmblemBadge(state: state, size: 42, dark: dark)
        VStack(alignment: .leading, spacing: 2) {
          Text(state.text)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(dark ? Color.white : Color(red: 0.08, green: 0.08, blue: 0.09))
          Text(stale && state.running ? state.staleLabel : "Workspace Pilot")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        Spacer(minLength: 8)
        LiveClock(state: state, stale: stale, dark: dark, size: 14, compact: false)
      }
      if state.running, let progress = state.progress {
        ProgressView(value: min(1.0, max(0.0, progress)))
          .progressViewStyle(.linear)
          .tint(LiveTone.color(state, dark: dark))
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 14)
    .activityBackgroundTint(dark ? Color(red: 0.075, green: 0.078, blue: 0.090) : Color(red: 0.973, green: 0.973, blue: 0.965))
  }
}
