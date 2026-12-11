import AppKit
import Foundation
import UniformTypeIdentifiers

struct HandoffManifest: Codable {
    let mode: String
    let createdAt: String
    let files: [String]
    let texts: [String]
    let urls: [String]
    let debugTypes: [[String]]
}

@objc(ShareViewController)
final class ShareViewController: NSViewController {
    private var didStart = false

    override func loadView() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 48))
        let label = NSTextField(labelWithString: "正在接收微信内容...")
        label.alignment = .center
        label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        label.frame = NSRect(x: 12, y: 14, width: 196, height: 20)
        view.addSubview(label)
        self.view = view
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard !didStart else { return }
        didStart = true
        processExtensionItems()
    }

    private func processExtensionItems() {
        let mode = (Bundle.main.object(forInfoDictionaryKey: "WeChatRelayMode") as? String) ?? "pdf"
        guard let items = extensionContext?.inputItems as? [NSExtensionItem], !items.isEmpty else {
            finish(error: nil)
            return
        }

        let fm = FileManager.default
        let packageID = UUID().uuidString
        let packageURL = fm.temporaryDirectory.appendingPathComponent("WeChatRelay-\(packageID).wechatrelay", isDirectory: true)
        let filesDir = packageURL.appendingPathComponent("files", isDirectory: true)

        do {
            try fm.createDirectory(at: filesDir, withIntermediateDirectories: true)
        } catch {
            finish(error: error)
            return
        }

        let lock = NSLock()
        let group = DispatchGroup()
        var savedFiles: [String] = []
        var collectedTexts: [String] = []
        var collectedURLs: [String] = []
        var debugTypes: [[String]] = []
        var counter = 0

        func uniqueFilename(_ rawName: String, fallbackExt: String) -> String {
            lock.lock()
            defer { lock.unlock() }
            counter += 1
            let cleaned = rawName.isEmpty ? "item_\(counter).\(fallbackExt)" : rawName
            if !savedFiles.contains(cleaned) {
                return cleaned
            }
            let base = (cleaned as NSString).deletingPathExtension
            let ext = (cleaned as NSString).pathExtension
            return ext.isEmpty ? "\(base)_\(counter)" : "\(base)_\(counter).\(ext)"
        }

        func recordFile(from sourceURL: URL, preferredName: String? = nil) {
            let needsAccess = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if needsAccess { sourceURL.stopAccessingSecurityScopedResource() }
            }
            let ext = sourceURL.pathExtension.isEmpty ? "bin" : sourceURL.pathExtension
            let rawName: String
            if let preferred = preferredName, !preferred.isEmpty {
                let prefExt = (preferred as NSString).pathExtension
                if prefExt.isEmpty && !sourceURL.pathExtension.isEmpty {
                    rawName = "\(preferred).\(sourceURL.pathExtension)"
                } else {
                    rawName = preferred
                }
            } else {
                rawName = sourceURL.lastPathComponent
            }
            let destName = uniqueFilename(rawName, fallbackExt: ext)
            let destURL = filesDir.appendingPathComponent(destName)
            do {
                if fm.fileExists(atPath: destURL.path) {
                    try fm.removeItem(at: destURL)
                }
                try fm.copyItem(at: sourceURL, to: destURL)
                lock.lock()
                savedFiles.append(destName)
                lock.unlock()
            } catch {
                // Fallback: read data and write directly
                if let data = try? Data(contentsOf: sourceURL) {
                    if (try? data.write(to: destURL)) != nil {
                        lock.lock()
                        savedFiles.append(destName)
                        lock.unlock()
                    }
                }
            }
        }

        func recordData(_ data: Data, suggestedName: String?, fallbackExt: String) {
            let destName = uniqueFilename(suggestedName ?? "", fallbackExt: fallbackExt)
            let destURL = filesDir.appendingPathComponent(destName)
            if (try? data.write(to: destURL)) != nil {
                lock.lock()
                savedFiles.append(destName)
                lock.unlock()
            }
        }

        for item in items {
            if let attrText = item.attributedContentText?.string, !attrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lock.lock()
                collectedTexts.append(attrText)
                lock.unlock()
            }

            let providers = item.attachments ?? []
            for provider in providers {
                let types = provider.registeredTypeIdentifiers
                lock.lock()
                debugTypes.append(types)
                lock.unlock()

                group.enter()
                handleProvider(
                    provider,
                    types: types,
                    recordFile: recordFile,
                    recordData: recordData,
                    recordText: { text in
                        lock.lock()
                        collectedTexts.append(text)
                        lock.unlock()
                    },
                    recordURL: { urlString in
                        lock.lock()
                        collectedURLs.append(urlString)
                        lock.unlock()
                    },
                    completion: {
                        group.leave()
                    }
                )
            }
        }

        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            let iso = ISO8601DateFormatter()
            let manifest = HandoffManifest(
                mode: mode,
                createdAt: iso.string(from: Date()),
                files: savedFiles,
                texts: collectedTexts,
                urls: collectedURLs,
                debugTypes: debugTypes
            )
            let manifestURL = packageURL.appendingPathComponent("manifest.json")
            if let data = try? JSONEncoder().encode(manifest) {
                try? data.write(to: manifestURL)
            }

            let openConfig = NSWorkspace.OpenConfiguration()
            openConfig.activates = false
            NSWorkspace.shared.open(packageURL, configuration: openConfig) { _, _ in
                DispatchQueue.main.async {
                    self.finish(error: nil)
                }
            }
        }
    }

    private func handleProvider(
        _ provider: NSItemProvider,
        types: [String],
        recordFile: @escaping (URL, String?) -> Void,
        recordData: @escaping (Data, String?, String) -> Void,
        recordText: @escaping (String) -> Void,
        recordURL: @escaping (String) -> Void,
        completion: @escaping () -> Void
    ) {
        let fileURLType = UTType.fileURL.identifier
        let archiveType = UTType.zip.identifier
        let imageType = UTType.image.identifier
        let textType = UTType.plainText.identifier
        let webURLType = UTType.url.identifier

        if provider.hasItemConformingToTypeIdentifier(fileURLType) {
            provider.loadItem(forTypeIdentifier: fileURLType, options: nil) { item, _ in
                if let url = item as? URL {
                    recordFile(url, provider.suggestedName)
                } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    recordFile(url, provider.suggestedName)
                }
                completion()
            }
            return
        }

        if provider.hasItemConformingToTypeIdentifier(archiveType) {
            provider.loadFileRepresentation(forTypeIdentifier: archiveType) { url, _ in
                if let url {
                    recordFile(url, provider.suggestedName ?? "wechat_chat.zip")
                }
                completion()
            }
            return
        }

        if provider.hasItemConformingToTypeIdentifier(imageType) {
            provider.loadItem(forTypeIdentifier: imageType, options: nil) { item, _ in
                if let url = item as? URL {
                    recordFile(url, provider.suggestedName)
                } else if let data = item as? Data {
                    recordData(data, provider.suggestedName, "png")
                } else if let image = item as? NSImage,
                          let tiff = image.tiffRepresentation,
                          let rep = NSBitmapImageRep(data: tiff),
                          let png = rep.representation(using: .png, properties: [:]) {
                    recordData(png, provider.suggestedName, "png")
                }
                completion()
            }
            return
        }

        if provider.hasItemConformingToTypeIdentifier(webURLType) {
            provider.loadItem(forTypeIdentifier: webURLType, options: nil) { item, _ in
                if let url = item as? URL {
                    if url.isFileURL {
                        recordFile(url, provider.suggestedName)
                    } else {
                        recordURL(url.absoluteString)
                    }
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    recordURL(str)
                }
                completion()
            }
            return
        }

        if provider.hasItemConformingToTypeIdentifier(textType) {
            provider.loadItem(forTypeIdentifier: textType, options: nil) { item, _ in
                if let str = item as? String {
                    recordText(str)
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    recordText(str)
                }
                completion()
            }
            return
        }

        // Generic fallback: try first registered UTI as file representation
        if let firstType = types.first {
            provider.loadFileRepresentation(forTypeIdentifier: firstType) { url, _ in
                if let url {
                    recordFile(url, provider.suggestedName)
                }
                completion()
            }
            return
        }

        completion()
    }

    private func finish(error: Error?) {
        if let error {
            extensionContext?.cancelRequest(withError: error)
        } else {
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        }
    }
}
