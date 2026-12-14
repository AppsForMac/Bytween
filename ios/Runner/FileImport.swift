import Foundation

enum FileImport {
  static func stage(_ url: URL, target: URL, suggestedName: String?, count: inout Int) throws -> String {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    var coordinationError: NSError?
    var copyError: Error?
    var staged: URL?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
      do {
        var name = readable.lastPathComponent
        if let suggestedName, !suggestedName.isEmpty {
          let suggested = URL(fileURLWithPath: suggestedName)
          name = suggested.lastPathComponent
          if suggested.pathExtension.isEmpty, !readable.pathExtension.isEmpty {
            name += "." + readable.pathExtension
          }
        }
        if name.isEmpty || name == "." || name == ".." || name == "/" {
          name = "Untitled"
        }
        let destination = unique(target, name: name)
        try copy(readable, to: destination, count: &count, depth: 0)
        staged = destination
      } catch {
        copyError = error
      }
    }
    if let coordinationError { throw coordinationError }
    if let copyError { throw copyError }
    guard let path = staged?.path, FileManager.default.fileExists(atPath: path) else {
      throw CocoaError(.fileReadUnknown)
    }
    return path
  }

  private static func unique(_ parent: URL, name: String) -> URL {
    var destination = parent.appendingPathComponent(name)
    var index = 2
    while FileManager.default.fileExists(atPath: destination.path) {
      destination = parent.appendingPathComponent("\(index) - \(name)")
      index += 1
    }
    return destination
  }

  private static func copy(_ source: URL, to target: URL, count: inout Int, depth: Int) throws {
    count += 1
    guard count <= 10_000, depth < 32 else {
      throw NSError(domain: "Relluvio", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "The folder contains too many or deeply nested items."])
    }
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
    let values = try source.resourceValues(forKeys: keys)
    if values.isSymbolicLink == true { return }
    let manager = FileManager.default
    if values.isDirectory == true {
      try manager.createDirectory(at: target, withIntermediateDirectories: false)
      for child in try manager.contentsOfDirectory(at: source, includingPropertiesForKeys: Array(keys)) {
        try copy(child, to: target.appendingPathComponent(child.lastPathComponent),
          count: &count, depth: depth + 1)
      }
    } else if values.isRegularFile == true {
      try manager.copyItem(at: source, to: target)
    } else {
      throw CocoaError(.fileReadUnsupportedScheme)
    }
  }
}
