import AppKit
import UniformTypeIdentifiers

@MainActor
@objc(HDiffShareController)
final class ShareController: NSViewController {
    private let note = NSTextField(wrappingLabelWithString: "")
    private lazy var importButton = NSButton(title: "Compare", target: self, action: #selector(send))

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 124))
        preferredContentSize = view.bounds.size
        let heading = NSTextField(labelWithString: "Compare in hdiff")
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        note.stringValue = "Open the selected items in a new comparison."
        note.textColor = .secondaryLabelColor
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        importButton.bezelStyle = .rounded
        importButton.keyEquivalent = "\r"
        cancel.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [cancel, importButton])
        let stack = NSStackView(views: [heading, note, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
        ])
    }

    @objc private func cancel() {
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    @objc private func send() {
        guard let context = extensionContext else { return }
        importButton.isEnabled = false
        note.stringValue = "Reading shared items…"
        let inputs = (context.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        Task {
            let staging = IntakeDirectory(id: UUID())
            defer { staging.remove() }
            do {
                try staging.create()
                var items: [SharedInbox.Item] = []
                for (index, provider) in inputs.enumerated() {
                    if let item = try await read(provider, staging: staging.url, index: index) { items.append(item) }
                }
                guard let inbox = SharedInbox() else { throw IntakeFailure("The hdiff shared container is unavailable.") }
                try inbox.enqueue(items)
                DistributedNotificationCenter.default().post(name: SharedInbox.changed, object: nil)
                if let url = URL(string: "hdiff://inbox") { _ = await context.open(url) }
                context.completeRequest(returningItems: nil)
            } catch {
                note.stringValue = error.localizedDescription
                importButton.isEnabled = true
            }
        }
    }

    private func read(_ provider: NSItemProvider, staging: URL, index: Int) async throws -> SharedInbox.Item? {
        let suggestedName = provider.suggestedName
        for type in [UTType.fileURL, .image, .plainText, .url] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            let value: SharedInbox.Item? = try await withCheckedThrowingContinuation { continuation in
                provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { value, error in
                    do {
                        if let error { throw error }
                        if let url = value as? URL {
                            if url.isFileURL {
                                let folder = staging.appendingPathComponent(String(index), isDirectory: true)
                                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                                let target = folder.appendingPathComponent(url.lastPathComponent)
                                let scoped = url.startAccessingSecurityScopedResource()
                                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                                try FileManager.default.copyItem(at: url, to: target)
                                continuation.resume(returning: .file(target))
                            } else {
                                continuation.resume(returning: .data("Shared URL.txt", Data(url.absoluteString.utf8)))
                            }
                        } else if let text = value as? String {
                            continuation.resume(returning: .data("Shared Text.txt", Data(text.utf8)))
                        } else if let image = value as? NSImage, let tiff = image.tiffRepresentation {
                            continuation.resume(returning: .data("Shared Image.tiff", tiff))
                        } else if let data = value as? Data {
                            let name = suggestedName ?? (type == .image ? "Shared Image" : "Shared Text.txt")
                            continuation.resume(returning: .data(name, data))
                        } else {
                            continuation.resume(returning: nil)
                        }
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            if let value { return value }
        }
        return nil
    }
}
