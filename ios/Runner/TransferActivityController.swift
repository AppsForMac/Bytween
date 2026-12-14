import ActivityKit
import UIKit

@available(iOS 16.2, *)
@MainActor
final class TransferActivityController {
  private var activity: Activity<TransferActivityAttributes>?
  private var updateTask: Task<Void, Never>?

  func update(_ state: TransferActivityAttributes.ContentState) {
    let previousUpdate = updateTask
    updateTask = Task { [weak self] in
      await previousUpdate?.value
      await self?.apply(state)
    }
  }

  private func apply(_ state: TransferActivityAttributes.ContentState) async {
    if state.state == "idle" {
      for existing in Activity<TransferActivityAttributes>.activities {
        await existing.end(nil, dismissalPolicy: .immediate)
      }
      activity = nil
      return
    }

    let content = ActivityContent(
      state: state,
      staleDate: state.isActive ? Date.now.addingTimeInterval(15) : nil
    )
    if !state.isActive {
      if let activity {
        await activity.end(content, dismissalPolicy: .after(Date.now.addingTimeInterval(90)))
      }
      activity = nil
    } else if let activity {
      // Retain the handle until the transfer ends to respect an explicit dismissal.
      if activity.activityState == .active || activity.activityState == .stale {
        await activity.update(content)
      }
    } else if UIApplication.shared.applicationState == .active,
      ActivityAuthorizationInfo().areActivitiesEnabled
    {
      activity = try? Activity.request(
        attributes: TransferActivityAttributes(), content: content, pushType: nil
      )
    }
  }
}
