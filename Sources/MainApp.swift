import AppKit
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var didReceiveOpenEvent = false
    private var statusWindow: NSWindow?
    private var activeWorkCount = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Support CLI self-test: WeChatRelay --test-handoff /path/to/pkg.wechatrelay
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--test-handoff"), idx + 1 < args.count {
            let pkgURL = URL(fileURLWithPath: args[idx + 1])
            didReceiveOpenEvent = true
            handleHandoffPackage(pkgURL, deleteAfter: false) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    NSApp.terminate(nil)
                }
            }
            return
        }

        // If launched manually (no open URL within 0.4s), show concise setup window
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, !self.didReceiveOpenEvent else { return }
            self.showSetupWindow()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        didReceiveOpenEvent = true
        for url in urls {
            if url.pathExtension == "wechatrelay" {
                handleHandoffPackage(url, deleteAfter: true)
            }
        }
    }

    // MARK: - Core Workflow

    private func handleHandoffPackage(_ packageURL: URL, deleteAfter: Bool, onComplete: (() -> Void)? = nil) {
        activeWorkCount += 1

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let result = try ChatProcessor.process(handoffPackageURL: packageURL)
                if deleteAfter {
                    try? FileManager.default.removeItem(at: packageURL)
                }
                DispatchQueue.main.async {
                    self.finalizeExport(result, onComplete: onComplete)
                }
            } catch {
                DispatchQueue.main.async {
                    self.log("Process failed: \(error.localizedDescription)")
                    HUDToastController.shared.show(
                        title: "微信转发处理失败",
                        subtitle: error.localizedDescription,
                        accentColor: .systemRed,
                        actions: []
                    )
                    self.activeWorkCount -= 1
                    onComplete?()
                }
            }
        }
    }

    private func finalizeExport(_ export: ProcessedExport, onComplete: (() -> Void)? = nil) {
        if export.mode == "pdf" {
            let pdfFilename = "\(sanitizePDFName(export.title)).pdf"
            let pdfURL = export.exportDir.appendingPathComponent(pdfFilename)

            PDFRenderer.render(htmlURL: export.htmlURL, outputPDFURL: pdfURL) { [weak self] pdfResult in
                guard let self else { return }
                defer {
                    self.activeWorkCount -= 1
                    onComplete?()
                }

                switch pdfResult {
                case .success(let url):
                    self.copyFileToPasteboard(url)
                    let detail = "\(url.lastPathComponent) · \(export.messageCount) 条 / \(export.imageCount) 图"
                    HUDToastController.shared.show(
                        title: "PDF 已生成并复制到剪贴板（直接 ⌘V）",
                        subtitle: detail,
                        accentColor: NSColor(calibratedRed: 0.88, green: 0.22, blue: 0.25, alpha: 1),
                        actions: [
                            HUDAction(title: "在访达中显示") {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            },
                            HUDAction(title: "打开 PDF") {
                                NSWorkspace.shared.open(url)
                            },
                            HUDAction(title: "复制 MD 目录") {
                                self.copyTextToPasteboard(export.exportDir.path)
                                HUDToastController.shared.show(
                                    title: "已复制目录路径",
                                    subtitle: export.exportDir.path,
                                    accentColor: .systemIndigo,
                                    actions: [],
                                    duration: 2.5
                                )
                            },
                        ]
                    )
                case .failure(let err):
                    self.log("PDF render failed: \(err.localizedDescription)")
                    self.copyTextToPasteboard(export.exportDir.path)
                    HUDToastController.shared.show(
                        title: "PDF 生成失败，已改为复制导出目录",
                        subtitle: err.localizedDescription,
                        accentColor: .systemOrange,
                        actions: [
                            HUDAction(title: "在访达中显示") {
                                NSWorkspace.shared.activateFileViewerSelecting([export.exportDir])
                            },
                        ]
                    )
                }
            }
        } else {
            // Mode: "ai" — copy extracted directory path (with chat.md + media/) for immediate AI use
            copyTextToPasteboard(export.exportDir.path)

            var actions: [HUDAction] = [
                HUDAction(title: "生成并复制 PDF") { [weak self] in
                    self?.generatePDFOnDemand(for: export)
                },
            ]
            if let zipURL = export.originalZipURL {
                actions.append(HUDAction(title: "复制原 ZIP") { [weak self] in
                    self?.copyFileToPasteboard(zipURL)
                    HUDToastController.shared.show(
                        title: "原 ZIP 已复制到剪贴板（直接 ⌘V）",
                        subtitle: zipURL.lastPathComponent,
                        accentColor: .systemBlue,
                        actions: [],
                        duration: 2.5
                    )
                })
            }
            actions.append(HUDAction(title: "在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([export.markdownURL])
            })

            let detail = "\(export.exportDir.lastPathComponent) · \(export.messageCount) 条 / \(export.imageCount) 图"
            HUDToastController.shared.show(
                title: "已解包并复制目录路径（给 AI 直接 ⌘V）",
                subtitle: detail,
                accentColor: NSColor(calibratedRed: 0.34, green: 0.38, blue: 0.96, alpha: 1),
                actions: actions
            )

            activeWorkCount -= 1
            onComplete?()
        }
    }

    private func generatePDFOnDemand(for export: ProcessedExport) {
        let pdfURL = export.exportDir.appendingPathComponent("\(sanitizePDFName(export.title)).pdf")
        PDFRenderer.render(htmlURL: export.htmlURL, outputPDFURL: pdfURL) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let url):
                self.copyFileToPasteboard(url)
                HUDToastController.shared.show(
                    title: "PDF 已生成并复制到剪贴板（直接 ⌘V）",
                    subtitle: url.lastPathComponent,
                    accentColor: NSColor(calibratedRed: 0.88, green: 0.22, blue: 0.25, alpha: 1),
                    actions: [
                        HUDAction(title: "打开 PDF") { NSWorkspace.shared.open(url) },
                        HUDAction(title: "在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) },
                    ]
                )
            case .failure(let err):
                HUDToastController.shared.show(
                    title: "PDF 生成失败",
                    subtitle: err.localizedDescription,
                    accentColor: .systemRed,
                    actions: []
                )
            }
        }
    }

    // MARK: - Pasteboard

    private func copyFileToPasteboard(_ fileURL: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([fileURL as NSURL])
    }

    private func copyTextToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    private func sanitizePDFName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = name.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "微信聊天记录" : String(cleaned.prefix(50))
    }

    // MARK: - Setup Window (when opened manually)

    private func showSetupWindow() {
        NSApp.setActivationPolicy(.regular)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 260),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "WeChatRelay — 微信聊天转发助手"
        win.center()
        win.isReleasedWhenClosed = false

        let content = NSView(frame: win.contentView!.bounds)

        let title = NSTextField(labelWithString: "微信转发扩展已就绪")
        title.font = NSFont.systemFont(ofSize: 16, weight: .semibold)
        title.frame = NSRect(x: 24, y: 206, width: 412, height: 24)
        content.addSubview(title)

        let bodyText = """
        1. 点击下方「打开系统共享设置」，勾选「聊天记录转 PDF」和「聊天记录发给 AI」。
        2. 在微信里多选聊天记录 → 合并转发 → 其他应用 → 选择电脑中的应用。
        3. 导出目录：~/WeChatExports/
           • 聊天记录转 PDF：生成带图 A4 PDF 并直接复制到剪贴板（⌘V 可粘贴）。
           • 聊天记录发给 AI：解包为 chat.md + media 原图，复制目录路径给 AI。
        """
        let body = NSTextField(wrappingLabelWithString: bodyText)
        body.font = NSFont.systemFont(ofSize: 12.5)
        body.textColor = .secondaryLabelColor
        body.frame = NSRect(x: 24, y: 74, width: 412, height: 120)
        content.addSubview(body)

        let openExtBtn = NSButton(title: "打开系统共享设置", target: self, action: #selector(openSharingSettings))
        openExtBtn.bezelStyle = .rounded
        openExtBtn.keyEquivalent = "\r"
        openExtBtn.frame = NSRect(x: 24, y: 24, width: 150, height: 32)
        content.addSubview(openExtBtn)

        let openDirBtn = NSButton(title: "打开导出目录", target: self, action: #selector(openExportsFolder))
        openDirBtn.bezelStyle = .rounded
        openDirBtn.frame = NSRect(x: 186, y: 24, width: 120, height: 32)
        content.addSubview(openDirBtn)

        win.contentView = content
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.statusWindow = win
    }

    @objc private func openSharingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences?Sharing") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openExportsFolder() {
        try? FileManager.default.createDirectory(at: ChatProcessor.exportsRoot, withIntermediateDirectories: true)
        NSWorkspace.shared.open(ChatProcessor.exportsRoot)
    }

    private func log(_ msg: String) {
        let logURL = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("WeChatExports/.wechatrelay.log")
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(msg)\n"
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logURL.path),
               let fh = try? FileHandle(forWritingTo: logURL) {
                fh.seekToEndOfFile()
                fh.write(data)
                fh.closeFile()
            } else {
                try? data.write(to: logURL)
            }
        }
    }
}

@main
struct WeChatRelayMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
