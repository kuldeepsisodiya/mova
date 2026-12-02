import ActivityKit
import SwiftUI
import WidgetKit

@main
struct MovaLiveBundle: WidgetBundle {
    var body: some Widget {
        MovaLiveActivity()
    }
}

/// Monochrome like the app: white on black, green only for the live dot.
struct MovaLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MovaActivityAttributes.self) { context in
            LockScreenView(context: context)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        LiveDot(paused: context.state.isPaused)
                        Text(context.attributes.pairLabel).font(.caption.weight(.semibold))
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.attributes.startedAt, style: .timer)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 64)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    TranslationText(state: context.state, lines: 3)
                        .padding(.horizontal, 4)
                }
            } compactLeading: {
                LiveDot(paused: context.state.isPaused)
            } compactTrailing: {
                // The compact space is narrow: just the target language ("EN").
                Text(context.attributes.pairLabel.components(separatedBy: "→").last?
                        .trimmingCharacters(in: .whitespaces) ?? context.attributes.pairLabel)
                    .font(.caption2.weight(.semibold))
            } minimal: {
                LiveDot(paused: context.state.isPaused)
            }
            .keylineTint(.white)
        }
    }
}

private struct LockScreenView: View {
    let context: ActivityViewContext<MovaActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                LiveDot(paused: context.state.isPaused)
                Text("mova").font(.subheadline.weight(.bold))
                Text(context.attributes.pairLabel).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(context.attributes.startedAt, style: .timer)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 64)
            }
            TranslationText(state: context.state, lines: 3)
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}

private struct TranslationText: View {
    let state: MovaActivityAttributes.ContentState
    let lines: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if state.translation.isEmpty {
                Text(state.isPaused ? "Paused" : "Translating. Translations appear here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text(state.translation)
                    .font(.headline)
                    .lineLimit(lines)
                if !state.original.isEmpty {
                    Text(state.original)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LiveDot: View {
    let paused: Bool
    var body: some View {
        Circle()
            .fill(paused ? Color.secondary : Color.green)
            .frame(width: 8, height: 8)
            .accessibilityLabel(paused ? "Paused" : "Live")
    }
}
