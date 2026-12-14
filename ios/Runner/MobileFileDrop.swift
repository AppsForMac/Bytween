import UIKit
import UniformTypeIdentifiers

final class MobileFileDrop: NSObject, UIDropInteractionDelegate {
  typealias StageFile = (URL, URL, String?, inout Int) throws -> String

  private let root: URL
  private let stage: StageFile
  private let update: (String, Any) -> Void
  private var importing = false
  private(set) lazy var interaction = UIDropInteraction(delegate: self)

  init(root: URL, stage: @escaping StageFile, update: @escaping (String, Any) -> Void) {
    self.root = root
    self.stage = stage
    self.update = update
  }

  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
    !importing && session.localDragSession == nil && session.items.allSatisfy {
      type(for: $0.itemProvider) != nil
    }
  }

  func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: any UIDropSession) {
    update("mobileDropHover", true)
  }

  func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession) {
    update("mobileDropHover", false)
  }

  func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession) {
    update("mobileDropHover", false)
  }

  func dropInteraction(
    _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
  ) -> UIDropProposal {
    UIDropProposal(operation: importing ? .forbidden : .copy)
  }

  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
    guard !importing else { return }
    importing = true
    update("mobileDropHover", false)
    let target = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let batch = DropBatch(target: target, stage: stage, count: session.items.count)
    let group = DispatchGroup()
    for (index, item) in session.items.enumerated() {
      let provider = item.itemProvider
      guard let type = type(for: provider) else { continue }
      group.enter()
      let name = provider.suggestedName
      let copy: (URL?, Error?) -> Void = { url, error in
        batch.copy(index: index, url: url, name: name, error: error)
        group.leave()
      }
      if type == .fileURL {
        _ = provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, error in
          copy(item as? URL, error)
        }
      } else {
        // The provider may remove a temporary file when its callback returns.
        _ = provider.loadInPlaceFileRepresentation(forTypeIdentifier: type.identifier) { url, _, error in
          copy(url, error)
        }
      }
    }
    group.notify(queue: .main) { [self] in
      importing = false
      batch.finish(discard: interaction.view == nil) { result in
        switch result {
        case .success(let paths):
          update("mobileDropFiles", paths)
        case .failure(let error):
          update("mobileDropError", error.localizedDescription)
        }
      }
    }
  }

  private func type(for provider: NSItemProvider) -> UTType? {
    let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
    return types.first(where: { $0.conforms(to: .directory) })
      ?? types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .url) })
      ?? types.first(where: { $0 == .fileURL })
  }
}
