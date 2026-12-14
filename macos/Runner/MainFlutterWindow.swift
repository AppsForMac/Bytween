import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var transferDock: TransferDock?
  private var attention: WindowAttention?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    transferDock = TransferDock(window: self, messenger: flutterViewController.engine.binaryMessenger)
    attention = WindowAttention(window: self, messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}


/// Dock badge, dock bounce and focus for incoming requests.
private final class WindowAttention {
  private weak var window: NSWindow?
  private let channel: FlutterMethodChannel
  private var request: Int?

  init(window: NSWindow, messenger: FlutterBinaryMessenger) {
    self.window = window
    channel = FlutterMethodChannel(name: "io.github.appsformac.datadash/attention", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "setBadge":
        let count = call.arguments as? Int ?? 0
        NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
        if count == 0, let request = self.request {
          NSApp.cancelUserAttentionRequest(request)
          self.request = nil
        }
        result(nil)
      case "requestAttention":
        if !NSApp.isActive {
          let critical = call.arguments as? Bool ?? false
          self.request = NSApp.requestUserAttention(critical ? .criticalRequest : .informationalRequest)
        }
        result(nil)
      case "focus":
        if let window = self.window {
          if window.isMiniaturized { window.deminiaturize(nil) }
          window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
