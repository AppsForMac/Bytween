import ActivityKit
import SwiftUI
import WidgetKit

@main
struct TransferActivityWidget: Widget {
  private let tint = Color(red: 0.59, green: 0.92, blue: 0.83)
  private let transferURL = URL(string: "datadash-open://transfers")

  var body: some WidgetConfiguration {
    ActivityConfiguration(for: TransferActivityAttributes.self) { context in
      VStack(alignment: .leading, spacing: 10) {
        Label("Datadash", systemImage: context.isStale ? "pause.fill" : context.state.icon)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(tint)
        TransferActivityDetails(context: context, tint: tint)
      }
      .padding(16)
      .foregroundStyle(.white)
      .activityBackgroundTint(Color(red: 0.08, green: 0.09, blue: 0.15))
      .activitySystemActionForegroundColor(tint)
      .widgetURL(transferURL)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Label("Datadash", systemImage: context.isStale ? "pause.fill" : context.state.icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
        }
        DynamicIslandExpandedRegion(.bottom) {
          TransferActivityDetails(context: context, tint: tint)
            .padding(.top, 5)
        }
      } compactLeading: {
        Image(systemName: context.isStale ? "pause.fill" : context.state.icon)
          .foregroundStyle(tint)
          .accessibilityLabel(context.isStale ? "Datadash updates paused" : "Datadash \(context.state.title)")
      } compactTrailing: {
        if let percent = context.state.percent {
          Text("\(percent)%")
            .font(.caption.weight(.semibold).monospacedDigit())
        }
      } minimal: {
        Image(systemName: context.isStale ? "pause.fill" : context.state.icon)
          .foregroundStyle(tint)
          .accessibilityLabel(context.isStale ? "Datadash updates paused" : "Datadash \(context.state.title)")
      }
      .keylineTint(tint)
      .widgetURL(transferURL)
    }
  }
}
