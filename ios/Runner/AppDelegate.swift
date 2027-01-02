import Flutter
import UIKit
import UserNotifications
import flutter_local_notifications
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, UIDocumentPickerDelegate {
  private var selectedDestination: URL?
  private var pendingResult: FlutterResult?
  private let fileQueue = DispatchQueue(label: "io.github.appsformac.bytween.files", qos: .userInitiated)
  private var fileChannel: FlutterMethodChannel?
  private var transferBridgeReady = false
  private var transferNavigationPending = false
  private var transferActivity: Any?
  private var mobileDrop: MobileFileDrop?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Incoming-request notifications show while the app is open and their
    // Decline action runs without opening the app.
    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    FlutterLocalNotificationsPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "io.github.appsformac.bytween/files",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    fileChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  func openTransfersFromActivity() {
    transferNavigationPending = true
    routeToTransfers()
  }

  private func routeToTransfers() {
    guard transferNavigationPending, transferBridgeReady, let fileChannel else { return }
    transferNavigationPending = false
    fileChannel.invokeMethod("openTransfers", arguments: nil)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "openProject", let link = call.arguments as? String,
       ["https://buymeacoffee.com/samaypandey", "https://github.com/AppsForMac/Bytween"].contains(link),
       let url = URL(string: link) {
      UIApplication.shared.open(url, options: [:]) { ok in result(ok) }
      return
    }
    if call.method == "takeSharedItems" {
      guard let arguments = call.arguments as? [String: String], let target = arguments["target"] else {
        result(failure("A local folder was not supplied."))
        return
      }
      fileQueue.async { [self] in
        do {
          let batch = try ShareInbox.take(into: URL(fileURLWithPath: target, isDirectory: true))
          DispatchQueue.main.async { [self] in
            result(batch.payload)
            if batch.more { fileChannel?.invokeMethod("shareAvailable", arguments: nil) }
          }
        } catch {
          DispatchQueue.main.async { [self] in result(failure(error.localizedDescription)) }
        }
      }
      return
    }
    if call.method == "configureMobileDrop" {
      if let interaction = mobileDrop?.interaction {
        interaction.view?.removeInteraction(interaction)
      }
      mobileDrop = nil
      if let root = call.arguments as? String,
        let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
        let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first,
        let view = window.rootViewController?.view
      {
        let drop = MobileFileDrop(
          root: URL(fileURLWithPath: root, isDirectory: true),
          stage: FileImport.stage,
          update: { [weak self] method, value in
            self?.fileChannel?.invokeMethod(method, arguments: value)
          }
        )
        view.addInteraction(drop.interaction)
        mobileDrop = drop
      }
      result(nil)
      return
    }
    if call.method == "updateTransferStatus" {
      transferBridgeReady = true
      routeToTransfers()
      if #available(iOS 16.2, *), let values = call.arguments as? [String: Any],
        let state = values["state"] as? String
      {
        let controller = transferActivity as? TransferActivityController ?? TransferActivityController()
        transferActivity = controller
        controller.update(TransferActivityAttributes.ContentState(
          state: state,
          count: values["count"] as? Int ?? 0,
          percent: (values["percent"] as? Int).map { min(max(0, $0), 100) },
          etaSeconds: values["etaSeconds"] as? Int
        ))
      }
      result(nil)
      return
    }
    if call.method == "excludeFromBackup" {
      guard let paths = call.arguments as? [String] else {
        result(failure("A backup exclusion path was missing."))
        return
      }
      do {
        for path in paths {
          var folder = URL(fileURLWithPath: path, isDirectory: true)
          var values = URLResourceValues()
          values.isExcludedFromBackup = true
          try folder.setResourceValues(values)
        }
        result(nil)
      } catch {
        result(failure(error.localizedDescription))
      }
      return
    }
    guard call.method == "importFiles" || call.method == "importFolder" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard pendingResult == nil, let target = call.arguments as? String,
      let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive }),
      let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController
    else {
      result(failure("The document picker is unavailable."))
      return
    }
    var presenter = root
    while let visible = presenter.presentedViewController { presenter = visible }
    selectedDestination = URL(fileURLWithPath: target, isDirectory: true)
    pendingResult = result
    let picker = UIDocumentPickerViewController(
      forOpeningContentTypes: call.method == "importFolder" ? [.folder] : [.item],
      asCopy: false)
    picker.allowsMultipleSelection = true
    picker.delegate = self
    presenter.present(picker, animated: true)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pendingResult?([String]())
    pendingResult = nil
    selectedDestination = nil
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let target = selectedDestination, let result = pendingResult else { return }
    fileQueue.async { [self] in
      do {
        let files = try importFiles(urls, target: target)
        DispatchQueue.main.async { [self] in
          pendingResult = nil
          selectedDestination = nil
          result(files)
        }
      } catch {
        DispatchQueue.main.async { [self] in
          pendingResult = nil
          selectedDestination = nil
          result(failure(error.localizedDescription))
        }
      }
    }
  }

  private func importFiles(_ urls: [URL], target: URL) throws -> [String] {
    guard !urls.isEmpty else { return [] }
    let manager = FileManager.default
    try manager.createDirectory(at: target, withIntermediateDirectories: true)
    var count = 0
    return try urls.map { try FileImport.stage($0, target: target, suggestedName: nil, count: &count) }
  }

  private func failure(_ text: String) -> FlutterError {
    FlutterError(code: "files", message: text, details: nil)
  }
}
