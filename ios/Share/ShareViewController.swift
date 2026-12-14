import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
  private let detail = UILabel()
  private let saveButton = UIButton(type: .system)
  private let cancelButton = UIButton(type: .system)
  private let activity = UIActivityIndicatorView(style: .medium)

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    preferredContentSize = CGSize(width: 360, height: 230)

    let title = UILabel()
    title.text = "Send with Datadash"
    title.font = .preferredFont(forTextStyle: .title2)
    title.adjustsFontForContentSizeCategory = true
    title.accessibilityTraits.insert(.header)
    title.numberOfLines = 0
    detail.text = "Save these items as a draft, then open Datadash to choose a device."
    detail.font = .preferredFont(forTextStyle: .body)
    detail.adjustsFontForContentSizeCategory = true
    detail.numberOfLines = 0

    saveButton.configuration = .filled()
    saveButton.setTitle("Save draft", for: .normal)
    saveButton.addTarget(self, action: #selector(save), for: .touchUpInside)
    cancelButton.setTitle("Cancel", for: .normal)
    cancelButton.addTarget(self, action: #selector(close), for: .touchUpInside)

    let buttons = UIStackView(arrangedSubviews: [cancelButton, saveButton, activity])
    buttons.spacing = 16
    buttons.alignment = .center
    activity.isHidden = true
    let layout = UIStackView(arrangedSubviews: [title, detail, buttons])
    layout.axis = .vertical
    layout.spacing = 16
    layout.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(layout)
    NSLayoutConstraint.activate([
      layout.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
      layout.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
      layout.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
    ])
  }

  @objc private func close() {
    extensionContext?.completeRequest(returningItems: nil)
  }

  @objc private func save() {
    saveButton.isEnabled = false
    cancelButton.isEnabled = false
    activity.isHidden = false
    activity.startAnimating()
    Task { [self] in
      defer {
        activity.stopAnimating()
        activity.isHidden = true
        cancelButton.isEnabled = true
      }
      do {
        try await saveDraft()
        detail.text = "Draft saved. Open Datadash to choose a device and send."
        saveButton.isHidden = true
        cancelButton.setTitle("Done", for: .normal)
      } catch {
        detail.text = error.localizedDescription
        saveButton.isEnabled = true
      }
      UIAccessibility.post(notification: .announcement, argument: detail.text)
    }
  }

  private func saveDraft() async throws {
    let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
    let providers = items.flatMap { $0.attachments ?? [] }
    guard providers.count <= 32 else { throw shareError("Share up to 32 items at a time.") }
    let pending = try ShareInbox.prepare()
    do {
      let files = providers.compactMap { provider in fileType(provider).map { (provider, $0) } }
      if !files.isEmpty {
        let directory = pending.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        var count = 0
        for (provider, type) in files {
          count = try await stage(provider, type: type, in: directory, count: count)
        }
      } else {
        throw shareError("Choose files or a folder to send.")
      }
      try ShareInbox.publish(pending)
    } catch {
      try? FileManager.default.removeItem(at: pending)
      throw error
    }
  }

  private func fileType(_ provider: NSItemProvider) -> UTType? {
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) { return .fileURL }
    if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) { return nil }
    let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
    return types.first(where: { $0.conforms(to: .directory) })
      ?? types.first(where: { $0.conforms(to: .data) && $0 != .data && !$0.conforms(to: .plainText) })
      ?? (provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
        ? nil : types.first(where: { $0.conforms(to: .data) }))
  }

  private func stage(_ provider: NSItemProvider, type: UTType, in target: URL, count: Int) async throws -> Int {
    try await withCheckedThrowingContinuation { continuation in
      let name = type == .fileURL ? nil : provider.suggestedName
      let copy: (URL?, Error?) -> Void = { url, error in
        guard let url, url.isFileURL else {
          continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
          return
        }
        do {
          // A provider may delete this temporary file as soon as its callback returns.
          var count = count
          _ = try FileImport.stage(url, target: target, suggestedName: name, count: &count)
          continuation.resume(returning: count)
        } catch {
          continuation.resume(throwing: error)
        }
      }
      if type == .fileURL {
        provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, error in
          copy(item as? URL, error)
        }
      } else {
        _ = provider.loadInPlaceFileRepresentation(forTypeIdentifier: type.identifier) { url, _, error in
          copy(url, error)
        }
      }
    }
  }

  private func shareError(_ message: String) -> NSError {
    NSError(domain: "DatadashShare", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
  }
}
