import SwiftUI
import WidgetKit

struct TransferActivityDetails: View {
  let context: ActivityViewContext<TransferActivityAttributes>
  let tint: Color

  var body: some View {
    let state = context.state
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(context.isStale ? "Updates paused" : state.title)
          .font(.headline)
        Spacer(minLength: 12)
        if let percent = state.percent {
          Text("\(percent)%")
            .font(.headline.monospacedDigit())
            .foregroundStyle(tint)
        }
      }
      if let percent = state.percent {
        ProgressView(value: Double(percent), total: 100)
          .tint(tint)
          .accessibilityHidden(true)
      }
      if context.isStale {
        Text("Open Datadash to check the transfer.")
          .font(.caption)
          .foregroundStyle(.white.opacity(0.72))
      } else if state.count > 1 || state.etaSeconds != nil {
        Text(detail)
          .font(.caption.monospacedDigit())
          .foregroundStyle(.white.opacity(0.72))
      }
    }
    .accessibilityElement(children: .combine)
  }

  private var detail: String {
    var parts: [String] = []
    if context.state.count > 1 {
      parts.append("\(context.state.count) transfers")
    }
    if let seconds = context.state.etaSeconds {
      let units: Set<Duration.UnitsFormatStyle.Unit> = seconds >= 3600
        ? [.hours, .minutes] : [.minutes, .seconds]
      let time = Duration.seconds(seconds).formatted(
        .units(allowed: units, width: .abbreviated)
      )
      parts.append("\(time) left")
    }
    return parts.joined(separator: " · ")
  }
}
