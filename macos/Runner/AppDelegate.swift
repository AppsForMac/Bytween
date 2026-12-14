import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private var shareChannel: FlutterMethodChannel?
  private var sharedFiles: [URL] = []
  private var leasedFiles: [URL] = []
  private var scopedFiles: [URL] = []

  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    NSApp.servicesProvider = self
    guard let controller = mainFlutterWindow?.contentViewController as? FlutterViewController else {
      return
    }
    let channel = FlutterMethodChannel(
      name: "io.github.appsformac.datadash/files", binaryMessenger: controller.engine.binaryMessenger)
    shareChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "releaseSharedItems" {
        self?.scopedFiles.forEach { $0.stopAccessingSecurityScopedResource() }
        self?.scopedFiles.removeAll()
        self?.leasedFiles.removeAll()
        result(nil)
        return
      }
      guard call.method == "takeSharedItems" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let self, self.leasedFiles.isEmpty, !self.sharedFiles.isEmpty else {
        result(nil)
        return
      }
      let files = self.sharedFiles
      self.sharedFiles.removeAll()
      self.leasedFiles = files
      self.scopedFiles = files.filter { $0.startAccessingSecurityScopedResource() }
      result(["paths": files.map(\.path)])
    }
  }

  @objc(sendWithDatadash:userData:error:)
  func sendWithDatadash(
    _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?
  ) {
    let paths = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      as? [URL] ?? []
    guard !paths.isEmpty else {
      error?.pointee = "No files were selected."
      return
    }
    sharedFiles.append(contentsOf: paths)
    if #available(macOS 14.0, *) {
      NSApp.activate()
    } else {
      NSApp.activate(ignoringOtherApps: true)
    }
    mainFlutterWindow?.makeKeyAndOrderFront(nil)
    shareChannel?.invokeMethod("shareAvailable", arguments: nil)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
