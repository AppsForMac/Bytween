import Foundation

// Every read and write of the accumulated drop results runs on queue.
final class DropBatch: @unchecked Sendable {
  private let queue = DispatchQueue(label: "io.github.appsformac.datadash.drop", qos: .userInitiated)
  private let target: URL
  private let stage: MobileFileDrop.StageFile
  private var paths: [String?]
  private var count = 0
  private var failure: Error?

  init(target: URL, stage: @escaping MobileFileDrop.StageFile, count: Int) {
    self.target = target
    self.stage = stage
    paths = Array(repeating: nil, count: count)
  }

  func copy(index: Int, url: URL?, name: String?, error: Error?) {
    queue.sync {
      guard failure == nil else { return }
      guard let url, url.isFileURL else {
        failure = error ?? CocoaError(.fileReadUnknown)
        return
      }
      do {
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        paths[index] = try stage(url, target, name, &count)
      } catch {
        failure = error
      }
    }
  }

  func finish(discard: Bool, completion: @escaping (Result<[String], Error>) -> Void) {
    queue.async { [self] in
      if discard || failure != nil { try? FileManager.default.removeItem(at: target) }
      guard !discard else { return }
      let result = failure.map { Result<[String], Error>.failure($0) }
        ?? .success(paths.compactMap { $0 })
      DispatchQueue.main.async { completion(result) }
    }
  }
}
