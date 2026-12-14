import Cocoa
import FlutterMacOS

final class TransferDock {
  private weak var mainWindow: NSWindow?
  private let channel: FlutterMethodChannel
  private let panel = NSPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: true)
  private let surface = DockSurface()
  private var collapseWork: DispatchWorkItem?
  private var screenObserver: NSObjectProtocol?
  private var closeObserver: NSObjectProtocol?
  private var enabled = false
  private var expanded = false
  private var hovered = false
  private var dragging = false

  init(window: NSWindow, messenger: FlutterBinaryMessenger) {
    self.mainWindow = window
    channel = FlutterMethodChannel(
      name: "io.github.appsformac.datadash/desktop_dock", binaryMessenger: messenger)

    panel.contentView = surface
    panel.title = "Datadash Transfer Dock"
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.isReleasedWhenClosed = false

    surface.onHover = { [weak self] value in
      self?.hovered = value
      self?.refreshExpansion()
    }
    surface.onDrag = { [weak self] value in
      self?.dragging = value
      self?.refreshExpansion()
    }
    surface.onDrop = { [weak self] urls in self?.drop(urls) }
    surface.onOpen = { [weak self] transfers in self?.open(transfers: transfers) }
    screenObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil, queue: .main
    ) { [weak self] _ in self?.position(animated: false) }
    closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: window, queue: .main
    ) { [weak self] _ in self?.setEnabled(false) }

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "update":
        guard let data = call.arguments as? [String: Any] else {
          return result(FlutterError(code: "invalid-arguments", message: nil, details: nil))
        }
        surface.update(
          active: data["active"] as? Bool ?? false,
          status: data["status"] as? String ?? "Drop files or folders",
          title: data["title"] as? String ?? "",
          percent: data["percent"] as? Int ?? 0,
          draftCount: data["draftCount"] as? Int ?? 0)
        setEnabled(data["enabled"] as? Bool ?? true)
        result(nil)
      case "setEnabled":
        setEnabled(call.arguments as? Bool ?? false)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  deinit {
    if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
  }

  private func setEnabled(_ value: Bool) {
    guard value != enabled else { return }
    enabled = value
    if enabled {
      position(animated: false)
      panel.orderFrontRegardless()
    } else {
      collapseWork?.cancel()
      expanded = false
      hovered = false
      dragging = false
      panel.orderOut(nil)
    }
  }

  private func position(animated: Bool) {
    guard enabled else { return }
    let screens = NSScreen.screens
    let screen = screens.first { screen in
      if #available(macOS 12.0, *) { return screen.safeAreaInsets.top > 0 }
      return false
    } ?? screens.first
    guard let screen else { return }
    let size = expanded ? NSSize(width: 346, height: 133) : NSSize(width: 210, height: 36)
    var top = screen.visibleFrame.maxY - 5
    if #available(macOS 12.0, *), screen.safeAreaInsets.top > 0 {
      top = screen.frame.maxY - screen.safeAreaInsets.top
    }
    let frame = NSRect(
      x: (screen.frame.midX - size.width / 2).rounded(), y: top - size.height,
      width: size.width, height: size.height)
    if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.22
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().setFrame(frame, display: true)
      }
    } else {
      panel.setFrame(frame, display: true)
    }
  }

  private func refreshExpansion() {
    collapseWork?.cancel()
    if hovered || dragging {
      setExpanded(true)
    } else {
      let collapse = DispatchWorkItem { [weak self] in self?.setExpanded(false) }
      collapseWork = collapse
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.42, execute: collapse)
    }
  }

  private func setExpanded(_ value: Bool) {
    guard value != expanded else { return }
    expanded = value
    position(animated: true)
  }

  private func drop(_ urls: [URL]) {
    let accessed = urls.filter { $0.startAccessingSecurityScopedResource() }
    channel.invokeMethod("dropFiles", arguments: urls.map(\.path)) { _ in
      for url in accessed { url.stopAccessingSecurityScopedResource() }
    }
  }

  private func open(transfers: Bool) {
    channel.invokeMethod(transfers ? "openTransfers" : "openDraft", arguments: nil)
    if #available(macOS 14.0, *) {
      NSApp.activate()
    } else {
      NSApp.activate(ignoringOtherApps: true)
    }
    mainWindow?.deminiaturize(nil)
    mainWindow?.makeKeyAndOrderFront(nil)
  }
}

private final class DockSurface: NSView {
  private let heading = NSButton(title: "Datadash", target: nil, action: nil)
  private let detail = NSTextField(labelWithString: "Drop files or folders")
  private let draft = NSButton(title: "Open Send", target: nil, action: nil)
  private let transfers = NSButton(title: "Transfers", target: nil, action: nil)
  private let background = NSColor(srgbRed: 0.09, green: 0.10, blue: 0.16, alpha: 1)
  private let accent = NSColor(srgbRed: 0.64, green: 0.61, blue: 1, alpha: 1)
  private var active = false
  private var percent = 0
  private var dragging = false
  var onHover: ((Bool) -> Void)?
  var onDrag: ((Bool) -> Void)?
  var onDrop: (([URL]) -> Void)?
  var onOpen: ((Bool) -> Void)?

  override var isFlipped: Bool { true }

  init() {
    super.init(frame: .zero)
    autoresizingMask = [.width, .height]
    wantsLayer = true
    registerForDraggedTypes([.fileURL])

    heading.target = self
    heading.action = #selector(openPrimary)
    heading.isBordered = false
    heading.alignment = .center
    heading.font = .systemFont(ofSize: 13, weight: .semibold)
    heading.contentTintColor = .white
    heading.appearance = NSAppearance(named: .darkAqua)
    addSubview(heading)

    detail.font = .systemFont(ofSize: 12, weight: .medium)
    detail.textColor = NSColor(srgbRed: 0.77, green: 0.78, blue: 0.86, alpha: 1)
    detail.lineBreakMode = .byTruncatingMiddle
    addSubview(detail)

    for button in [draft, transfers] {
      button.target = self
      button.bezelStyle = .rounded
      button.appearance = NSAppearance(named: .darkAqua)
      button.font = .systemFont(ofSize: 12, weight: .medium)
      addSubview(button)
    }
    draft.action = #selector(openDraft)
    transfers.action = #selector(openTransfers)

    addTrackingArea(NSTrackingArea(
      rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
      owner: self))
    update(active: false, status: "Drop files or folders", title: "", percent: 0, draftCount: 0)
  }

  required init?(coder: NSCoder) { nil }

  func update(active: Bool, status: String, title: String, percent: Int, draftCount: Int) {
    self.active = active
    self.percent = min(100, max(0, percent))
    heading.title = active ? "\(status)   \(self.percent)%" : "Datadash  ·  Drop here"
    detail.stringValue = title.isEmpty ? status : title
    draft.title = draftCount == 0 ? "Open Send" : "Edit draft (\(draftCount))"
    needsDisplay = true
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsLayout = true
    needsDisplay = true
  }

  override func layout() {
    super.layout()
    heading.frame = NSRect(x: 10, y: 3, width: bounds.width - 20, height: 27)
    detail.frame = NSRect(x: 16, y: 44, width: bounds.width - 32, height: 19)
    let buttonWidth = max(0, (bounds.width - 40) / 2)
    draft.frame = NSRect(x: 16, y: 90, width: buttonWidth, height: 28)
    transfers.frame = NSRect(x: 24 + buttonWidth, y: 90, width: buttonWidth, height: 28)
    detail.isHidden = bounds.height < 65
    draft.isHidden = bounds.height < 120
    transfers.isHidden = draft.isHidden
  }

  override func draw(_ dirtyRect: NSRect) {
    let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 16, yRadius: 16)
    background.setFill()
    shape.fill()
    accent.withAlphaComponent(dragging ? 1 : 0.32).setStroke()
    shape.lineWidth = dragging ? 2 : 1
    shape.stroke()

    guard active || dragging else { return }
    let compact = bounds.height < 85
    let width = max(0, bounds.width - 32)
    let y: CGFloat = compact ? 29 : 72
    let track = NSRect(x: 16, y: y, width: width, height: compact ? 2 : 4)
    accent.withAlphaComponent(0.22).setFill()
    NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
    let fill = NSRect(x: track.minX, y: track.minY,
      width: dragging ? width : width * CGFloat(percent) / 100, height: track.height)
    accent.setFill()
    NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
  }

  override func mouseEntered(with event: NSEvent) { onHover?(true) }
  override func mouseExited(with event: NSEvent) { onHover?(false) }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard sender.draggingSourceOperationMask.contains(.copy),
          sender.draggingPasteboard.types?.contains(.fileURL) == true else { return [] }
    setDragging(true)
    return .copy
  }

  override func draggingExited(_ sender: NSDraggingInfo?) { setDragging(false) }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    dragging && sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
  }
  override func draggingEnded(_ sender: NSDraggingInfo) { setDragging(false) }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    setDragging(false)
    let urls = sender.draggingPasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    guard !urls.isEmpty else { return false }
    onDrop?(urls)
    return true
  }

  private func setDragging(_ dragging: Bool) {
    self.dragging = dragging
    needsDisplay = true
    onDrag?(dragging)
  }

  @objc private func openPrimary() { onOpen?(active) }
  @objc private func openDraft() { onOpen?(false) }
  @objc private func openTransfers() { onOpen?(true) }
}
