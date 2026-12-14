import Foundation

enum ShareInbox {
  private static let group = "group.io.github.appsformac.datadash"
  private static let manager = FileManager.default
  private static var root: URL? {
    manager.containerURL(forSecurityApplicationGroupIdentifier: group)?
      .appendingPathComponent("ShareInbox", isDirectory: true)
  }

  static func prepare() throws -> URL {
    guard var root else { throw CocoaError(.fileWriteNoPermission) }
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try root.setResourceValues(values)
    // A host app can kill the extension during a copy. Reclaim old partial batches.
    let children = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])
    for child in children where child.lastPathComponent.hasPrefix(".") {
      if let date = try? child.resourceValues(forKeys: [.creationDateKey]).creationDate,
        date < Date().addingTimeInterval(-86_400) {
        try? manager.removeItem(at: child)
      }
    }
    let pending = root.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
    try manager.createDirectory(at: pending, withIntermediateDirectories: false)
    return pending
  }

  static func publish(_ pending: URL) throws {
    let ready = pending.deletingLastPathComponent()
      .appendingPathComponent(String(pending.lastPathComponent.dropFirst()), isDirectory: true)
    try manager.moveItem(at: pending, to: ready)
  }

  static func take(into target: URL) throws -> (payload: [String: Any]?, more: Bool) {
    guard let root, manager.fileExists(atPath: root.path) else { return (nil, false) }
    let entries = try manager.contentsOfDirectory(
      at: root, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)
    let batches = entries.filter { batch in
      guard UUID(uuidString: batch.lastPathComponent) != nil else { return false }
      if manager.fileExists(atPath: batch.appendingPathComponent("files").path)
        || manager.fileExists(atPath: batch.appendingPathComponent("text").path) {
        return true
      }
      // The app may have quit after moving the files out of this batch.
      try? manager.removeItem(at: batch)
      return false
    }.sorted { created($0) < created($1) }
    guard let batch = batches.first else { return (nil, false) }
    let files = batch.appendingPathComponent("files", isDirectory: true)
    let payload: [String: Any]
    if manager.fileExists(atPath: files.path) {
      let names = try manager.contentsOfDirectory(atPath: files.path)
      try manager.moveItem(at: files, to: target)
      payload = ["paths": names.sorted().map { target.appendingPathComponent($0).path }]
    } else {
      let text = try String(contentsOf: batch.appendingPathComponent("text"), encoding: .utf8)
      payload = ["text": text]
    }
    try? manager.removeItem(at: batch)
    return (payload, batches.count > 1)
  }

  private static func created(_ url: URL) -> Date {
    (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
  }
}
