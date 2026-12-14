import ActivityKit
import Foundation

@available(iOS 16.2, *)
struct TransferActivityAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    let state: String
    let count: Int
    let percent: Int?
    let etaSeconds: Int?

    var isActive: Bool {
      ["waiting", "sending", "receiving", "transferring"].contains(state)
    }

    var title: String {
      switch state {
      case "waiting": "Waiting for approval"
      case "sending": "Sending"
      case "receiving": "Receiving"
      case "transferring": "Transferring"
      case "complete": "Transfer complete"
      case "paused": "Transfer paused"
      case "interrupted": "Transfer interrupted"
      case "declined": "Transfer declined"
      default: "Transfer stopped"
      }
    }

    var icon: String {
      switch state {
      case "waiting": "hourglass"
      case "sending": "arrow.up"
      case "receiving": "arrow.down"
      case "transferring": "arrow.up.arrow.down"
      case "complete": "checkmark"
      case "paused": "pause.fill"
      default: "exclamationmark"
      }
    }
  }
}
