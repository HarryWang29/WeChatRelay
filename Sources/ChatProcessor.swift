import Foundation

struct HandoffManifest: Codable {
    let mode: String
    let createdAt: String
    let files: [String]
    let texts: [String]
    let urls: [String]
    let debugTypes: [[String]]
}

struct ChatMessage {
    let sender: String?
    let timestamp: String?
    let body: String
    let attachments: [MediaAttachment]
}

struct MediaAttachment {
    let originalName: String
    let relativePath: String // e.g. "media/foo.jpg"
    let localURL: URL
    let isImage: Bool
    let isVideo: Bool
}

struct ProcessedExport {
    let mode: String
    let title: String
    let exportDir: URL
    let markdownURL: URL
    let htmlURL: URL
    let originalZipURL: URL?
    let messageCount: Int
    let imageCount: Int
    let attachmentCount: Int
}

final class ChatProcessor {
    static let exportsRoot = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("WeChatExports", isDirectory: true)

    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif", "svg"
    ]
    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "avi", "mkv", "webm"
    ]
    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown"
    ]

    static func process(handoffPackageURL: URL) throws -> ProcessedExport {
        let fm = FileManager.default
        let manifestURL = handoffPackageURL.appendingPathComponent("manifest.json")
        let filesDir = handoffPackageURL.appendingPathComponent("files", isDirectory: true)

        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(HandoffManifest.self, from: manifestData)

        let incomingFiles = (try? fm.contentsOfDirectory(
            at: filesDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        // Stage extraction in a temp folder first so we can name the final folder using parsed chat title
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("WeChatRelayStage-\(UUID().uuidString)", isDirectory: true)
        let stagingRawDir = stagingDir.appendingPathComponent("raw", isDirectory: true)
        try fm.createDirectory(at: stagingRawDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        var incomingZips: [URL] = []
        var looseIncomingFiles: [URL] = []

        for fileURL in incomingFiles {
            if fileURL.pathExtension.lowercased() == "zip" {
                incomingZips.append(fileURL)
                try unzip(zipURL: fileURL, to: stagingRawDir)
            } else {
                looseIncomingFiles.append(fileURL)
            }
        }

        var extractedFiles = looseIncomingFiles
        if !incomingZips.isEmpty {
            extractedFiles.append(contentsOf: collectFilesRecursively(in: stagingRawDir))
        }

        // Separate transcript text files vs media/attachments
        var textFiles: [URL] = []
        var mediaSourceFiles: [URL] = []

        for file in extractedFiles {
            if isTranscriptTextFile(file, rawRoot: stagingRawDir) {
                textFiles.append(file)
            } else {
                mediaSourceFiles.append(file)
            }
        }

        // Read all text content
        var combinedRawText: [String] = []
        for tf in textFiles.sorted(by: { $0.path < $1.path }) {
            if let str = readTextFile(tf), !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                combinedRawText.append(str)
            }
        }
        for txt in manifest.texts where !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            combinedRawText.append(txt)
        }
        for urlStr in manifest.urls where !urlStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            combinedRawText.append(urlStr)
        }

        // Pre-parse messages once to infer smart title (participants / snippet) if zip name is generic
        let tempMediaStubs: [MediaAttachment] = mediaSourceFiles.sorted(by: { $0.path < $1.path }).map { src in
            let name = src.lastPathComponent
            let ext = src.pathExtension.lowercased()
            return MediaAttachment(
                originalName: name,
                relativePath: "media/\(name)",
                localURL: src,
                isImage: imageExtensions.contains(ext),
                isVideo: videoExtensions.contains(ext)
            )
        }
        var dummyRefs: Set<String> = []
        let previewMessages = parseChatMessages(
            rawTexts: combinedRawText,
            mediaByName: Dictionary(uniqueKeysWithValues: tempMediaStubs.map { ($0.originalName, $0) }),
            allMedia: tempMediaStubs,
            referencedPaths: &dummyRefs
        )

        let rawTitle = inferTitle(
            incomingFiles: incomingFiles,
            messages: previewMessages,
            texts: manifest.texts
        )
        let safeTitle = sanitizeFilename(rawTitle)

        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        dateFmt.dateFormat = "yyyy-MM-dd_HHmmss"
        let stamp = dateFmt.string(from: Date())

        let exportDir = exportsRoot.appendingPathComponent("\(stamp)_\(safeTitle)", isDirectory: true)
        let mediaDir = exportDir.appendingPathComponent("media", isDirectory: true)
        let rawDir = exportDir.appendingPathComponent("raw", isDirectory: true)

        try fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)

        // Preserve original zip(s) and raw/ directory
        var originalZipURL: URL?
        for zipSrc in incomingZips {
            let savedZip = exportDir.appendingPathComponent(zipSrc.lastPathComponent)
            try fm.copyItem(at: zipSrc, to: savedZip)
            if originalZipURL == nil {
                originalZipURL = savedZip
            }
        }
        if !incomingZips.isEmpty {
            try fm.copyItem(at: stagingRawDir, to: rawDir)
        }

        // Copy media files into exportDir/media/ with collision-safe names
        var mediaByName: [String: MediaAttachment] = [:]
        var allMedia: [MediaAttachment] = []
        var usedMediaNames: Set<String> = []

        for src in mediaSourceFiles.sorted(by: { $0.path < $1.path }) {
            let originalName = src.lastPathComponent
            var targetName = originalName
            var idx = 1
            while usedMediaNames.contains(targetName) {
                idx += 1
                let base = (originalName as NSString).deletingPathExtension
                let ext = (originalName as NSString).pathExtension
                targetName = ext.isEmpty ? "\(base)_\(idx)" : "\(base)_\(idx).\(ext)"
            }
            usedMediaNames.insert(targetName)

            let dest = mediaDir.appendingPathComponent(targetName)
            try? fm.copyItem(at: src, to: dest)

            let ext = dest.pathExtension.lowercased()
            let att = MediaAttachment(
                originalName: originalName,
                relativePath: "media/\(targetName)",
                localURL: dest,
                isImage: imageExtensions.contains(ext),
                isVideo: videoExtensions.contains(ext)
            )
            allMedia.append(att)
            if mediaByName[originalName] == nil {
                mediaByName[originalName] = att
            }
            if src.path.hasPrefix(stagingRawDir.path + "/") {
                let rel = String(src.path.dropFirst(stagingRawDir.path.count + 1))
                mediaByName[rel] = att
            }
        }

        // Parse messages with real media paths
        var referencedMediaPaths: Set<String> = []
        let parsedMessages = parseChatMessages(
            rawTexts: combinedRawText,
            mediaByName: mediaByName,
            allMedia: allMedia,
            referencedPaths: &referencedMediaPaths
        )

        let unreferencedMedia = allMedia.filter { !referencedMediaPaths.contains($0.relativePath) }

        // Write chat.md
        let markdown = buildMarkdown(
            title: rawTitle,
            messages: parsedMessages,
            unreferencedMedia: unreferencedMedia
        )
        let markdownURL = exportDir.appendingPathComponent("chat.md")
        try markdown.write(to: markdownURL, atomically: true, encoding: .utf8)

        // Write chat.html (used for PDF rendering & browser preview)
        let html = buildHTML(
            title: rawTitle,
            messages: parsedMessages,
            unreferencedMedia: unreferencedMedia
        )
        let htmlURL = exportDir.appendingPathComponent("chat.html")
        try html.write(to: htmlURL, atomically: true, encoding: .utf8)

        let imageCount = allMedia.filter(\.isImage).count

        return ProcessedExport(
            mode: manifest.mode,
            title: rawTitle,
            exportDir: exportDir,
            markdownURL: markdownURL,
            htmlURL: htmlURL,
            originalZipURL: originalZipURL,
            messageCount: parsedMessages.count,
            imageCount: imageCount,
            attachmentCount: allMedia.count
        )
    }

    // MARK: - Helpers

    private static func unzip(zipURL: URL, to destination: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-xk", zipURL.path, destination.path]
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw NSError(
                domain: "WeChatRelay",
                code: Int(proc.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "解压失败（ditto exit \(proc.terminationStatus)）"]
            )
        }
    }

    private static func collectFilesRecursively(in dir: URL) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [URL] = []
        for case let url as URL in enumerator {
            if url.path.contains("__MACOSX") { continue }
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                result.append(url)
            }
        }
        return result
    }

    private static func isTranscriptTextFile(_ url: URL, rawRoot: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard textExtensions.contains(ext) else { return false }

        // Files inside WeChat's media subdir ("Images, videos, and files in chat history" / "聊天记录中的图片、视频和文件")
        // are user-sent attachments, NOT the chat transcript itself!
        let parentPath = url.deletingLastPathComponent().standardizedFileURL.path
        let rawPath = rawRoot.standardizedFileURL.path
        if parentPath == rawPath {
            return true
        }
        let lowerPath = url.path.lowercased()
        if lowerPath.contains("images, videos, and files") || lowerPath.contains("图片、视频和文件") {
            return false
        }
        let lowerName = url.lastPathComponent.lowercased()
        return lowerName.contains("chat history") || lowerName.contains("聊天记录")
    }

    private static func readTextFile(_ url: URL) -> String? {
        if let str = try? String(contentsOf: url, encoding: .utf8) {
            return str
        }
        if let str = try? String(contentsOf: url, encoding: .utf16) {
            return str
        }
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        return try? String(contentsOf: url, encoding: String.Encoding(rawValue: gb18030))
    }

    private static func inferTitle(
        incomingFiles: [URL],
        messages: [ChatMessage],
        texts: [String]
    ) -> String {
        // If zip has a meaningful non-generic name, keep it
        if let zip = incomingFiles.first(where: { $0.pathExtension.lowercased() == "zip" }) {
            let base = zip.deletingPathExtension().lastPathComponent
            let lower = base.lowercased()
            let isGeneric = lower.hasPrefix("chat history") || lower.hasPrefix("聊天记录")
            if !base.isEmpty && !isGeneric {
                return base
            }
        }

        // Otherwise build a crisp title from participants (+ first text snippet if single sender)
        var uniqueSenders: [String] = []
        for msg in messages {
            if let s = msg.sender?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                if !uniqueSenders.contains(s) {
                    uniqueSenders.append(s)
                }
            }
        }

        if uniqueSenders.count == 1 {
            let sender = cleanSenderForTitle(uniqueSenders[0])
            if let snippet = messages.compactMap({ m -> String? in
                let t = m.body.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t.components(separatedBy: .newlines).first
            }).first {
                let shortSnippet = String(snippet.prefix(16))
                return "\(sender) - \(shortSnippet)"
            }
            return "\(sender)的聊天记录"
        } else if uniqueSenders.count == 2 {
            let s1 = cleanSenderForTitle(uniqueSenders[0])
            let s2 = cleanSenderForTitle(uniqueSenders[1])
            return "\(s1)与\(s2)的聊天记录"
        } else if uniqueSenders.count >= 3 {
            let s1 = cleanSenderForTitle(uniqueSenders[0])
            let s2 = cleanSenderForTitle(uniqueSenders[1])
            return "\(s1)、\(s2)等\(uniqueSenders.count)人的聊天记录"
        }

        if let first = incomingFiles.first {
            let base = first.deletingPathExtension().lastPathComponent
            if !base.isEmpty { return base }
        }
        if let firstLine = texts.first?.components(separatedBy: .newlines).first?
            .trimmingCharacters(in: .whitespacesAndNewlines), !firstLine.isEmpty {
            return String(firstLine.prefix(24))
        }
        return "微信聊天记录"
    }

    private static func cleanSenderForTitle(_ sender: String) -> String {
        let trimmed = sender.trimmingCharacters(in: CharacterSet(charactersIn: " ·•-_"))
        return trimmed.isEmpty ? sender : String(trimmed.prefix(12))
    }

    private static func sanitizeFilename(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = name.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = String(cleaned.prefix(40))
        return clipped.isEmpty ? "chat" : clipped
    }

    private static func posixTimestampString(_ date: Date, format: String) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = format
        return fmt.string(from: date)
    }

    // MARK: - Chat Transcript Parser (WeChat 4.1.13 2-line + 1-line formats)

    private static func parseChatMessages(
        rawTexts: [String],
        mediaByName: [String: MediaAttachment],
        allMedia: [MediaAttachment],
        referencedPaths: inout Set<String>
    ) -> [ChatMessage] {
        var messages: [ChatMessage] = []

        // Standalone timestamp line (WeChat 4.1.13 native format):
        //   Line i:   ·阿芳
        //   Line i+1: 2026-12-11 19:19   (or 2026-12-11 19:19:05 / 2026/12/11 19:19)
        let tsOnlyRegex = try? NSRegularExpression(
            pattern: #"^\d{4}[-/年]\d{1,2}[-/月]\d{1,2}日?\s+\d{1,2}:\d{2}(?::\d{2})?$"#
        )
        // Single-line header fallbacks:
        //   "Sender 2026-12-11 17:04:50" or "[2026-12-11 17:04:50] Sender:"
        let headerRegex1 = try? NSRegularExpression(
            pattern: #"^(.+?)\s+(\d{4}[-/年]\d{1,2}[-/月]\d{1,2}日?\s+\d{1,2}:\d{2}(?::\d{2})?)$"#
        )
        let headerRegex2 = try? NSRegularExpression(
            pattern: #"^\[?(\d{4}[-/]\d{1,2}[-/]\d{1,2}\s+\d{1,2}:\d{2}(?::\d{2})?)\]?\s+(.+?)[:：]?$"#
        )

        // Media placeholder pattern: "[Photo] Weixin Image_202612111919_1.jpg" or "[图片] xxx.jpg"
        let mediaTagRegex = try? NSRegularExpression(
            pattern: #"^\[(Photo|Image|图片|Sticker|表情|Video|视频|File|文件)\]\s+(.+)$"#,
            options: [.caseInsensitive]
        )

        for raw in rawTexts {
            let lines = raw.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")

            var currentSender: String?
            var currentTimestamp: String?
            var currentLines: [String] = []
            var matchedStructured = false

            func flush() {
                let trimmedLines = trimEmptyBoundaryLines(currentLines)
                guard !trimmedLines.isEmpty || currentSender != nil else {
                    currentLines = []
                    return
                }

                var keptBodyLines: [String] = []
                var linkedAttachments: [MediaAttachment] = []
                var seenPaths: Set<String> = []

                for line in trimmedLines {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if let att = matchMediaPlaceholderLine(
                        trimmed,
                        regex: mediaTagRegex,
                        mediaByName: mediaByName,
                        allMedia: allMedia
                    ) {
                        if !seenPaths.contains(att.relativePath) {
                            linkedAttachments.append(att)
                            seenPaths.insert(att.relativePath)
                            referencedPaths.insert(att.relativePath)
                        }
                        // For non-image files (video/pdf/doc), we render an attachment card, no raw placeholder needed
                        continue
                    }

                    // Also detect bare filename mentions inside normal text lines
                    let inlineRefs = findReferencedMedia(in: line, mediaByName: mediaByName, allMedia: allMedia)
                    for att in inlineRefs where !seenPaths.contains(att.relativePath) {
                        linkedAttachments.append(att)
                        seenPaths.insert(att.relativePath)
                        referencedPaths.insert(att.relativePath)
                    }
                    keptBodyLines.append(line)
                }

                let bodyText = trimEmptyBoundaryLines(keptBodyLines).joined(separator: "\n")
                if !bodyText.isEmpty || !linkedAttachments.isEmpty {
                    messages.append(ChatMessage(
                        sender: currentSender,
                        timestamp: currentTimestamp,
                        body: bodyText,
                        attachments: linkedAttachments
                    ))
                }
                currentLines = []
            }

            var i = 0
            while i < lines.count {
                let line = lines[i]
                let trimmed = line.trimmingCharacters(in: .whitespaces)

                // Check 2-line WeChat 4.1.13 header: lines[i] = sender, lines[i+1] = timestamp
                if !trimmed.isEmpty,
                   trimmed.count <= 80,
                   !isTimestampOnly(trimmed, regex: tsOnlyRegex),
                   i + 1 < lines.count {
                    let nextTrimmed = lines[i + 1].trimmingCharacters(in: .whitespaces)
                    if isTimestampOnly(nextTrimmed, regex: tsOnlyRegex) {
                        if matchedStructured || !currentLines.isEmpty {
                            flush()
                        }
                        matchedStructured = true
                        currentSender = trimmed
                        currentTimestamp = nextTrimmed
                        i += 2
                        continue
                    }
                }

                // Check single-line header fallback
                if let match = matchSingleLineHeader(trimmed, regex1: headerRegex1, regex2: headerRegex2) {
                    if matchedStructured || !currentLines.isEmpty {
                        flush()
                    }
                    matchedStructured = true
                    currentSender = match.sender
                    currentTimestamp = match.timestamp
                    i += 1
                    continue
                }

                currentLines.append(line)
                i += 1
            }

            flush()
        }

        return messages
    }

    private static func trimEmptyBoundaryLines(_ lines: [String]) -> [String] {
        var start = 0
        var end = lines.count
        while start < end && lines[start].trimmingCharacters(in: .whitespaces).isEmpty {
            start += 1
        }
        while end > start && lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            end -= 1
        }
        return Array(lines[start..<end])
    }

    private static func isTimestampOnly(_ line: String, regex: NSRegularExpression?) -> Bool {
        guard !line.isEmpty, let regex else { return false }
        let range = NSRange(location: 0, length: (line as NSString).length)
        return regex.firstMatch(in: line, range: range) != nil
    }

    private static func matchSingleLineHeader(
        _ line: String,
        regex1: NSRegularExpression?,
        regex2: NSRegularExpression?
    ) -> (sender: String, timestamp: String)? {
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)

        if let m = regex1?.firstMatch(in: line, range: range), m.numberOfRanges == 3 {
            let sender = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let ts = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
            if !sender.isEmpty && sender.count <= 60 {
                return (sender, ts)
            }
        }
        if let m = regex2?.firstMatch(in: line, range: range), m.numberOfRanges == 3 {
            let ts = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let sender = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
            if !sender.isEmpty && sender.count <= 60 {
                return (sender, ts)
            }
        }
        return nil
    }

    private static func matchMediaPlaceholderLine(
        _ trimmedLine: String,
        regex: NSRegularExpression?,
        mediaByName: [String: MediaAttachment],
        allMedia: [MediaAttachment]
    ) -> MediaAttachment? {
        guard let regex else { return nil }
        let ns = trimmedLine as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: trimmedLine, range: range), match.numberOfRanges == 3 else {
            return nil
        }
        let targetName = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
        if let exact = mediaByName[targetName] {
            return exact
        }
        let baseName = (targetName as NSString).lastPathComponent
        if let exact = mediaByName[baseName] {
            return exact
        }
        return allMedia.first { $0.originalName.caseInsensitiveCompare(baseName) == .orderedSame }
    }

    private static func findReferencedMedia(
        in text: String,
        mediaByName: [String: MediaAttachment],
        allMedia: [MediaAttachment]
    ) -> [MediaAttachment] {
        var found: [MediaAttachment] = []
        var seen: Set<String> = []
        for att in allMedia {
            if text.contains(att.originalName) && !seen.contains(att.relativePath) {
                found.append(att)
                seen.insert(att.relativePath)
            }
        }
        for (key, att) in mediaByName {
            if key != att.originalName && text.contains(key) && !seen.contains(att.relativePath) {
                found.append(att)
                seen.insert(att.relativePath)
            }
        }
        return found
    }

    // MARK: - Markdown Generation

    private static func buildMarkdown(
        title: String,
        messages: [ChatMessage],
        unreferencedMedia: [MediaAttachment]
    ) -> String {
        var out: [String] = []
        let exportedAt = posixTimestampString(Date(), format: "yyyy-MM-dd HH:mm:ss")

        out.append("# \(title)")
        out.append("")
        out.append("> 导出时间：\(exportedAt)")
        out.append("")

        for msg in messages {
            if let sender = msg.sender {
                let ts = msg.timestamp.map { " `\($0)`" } ?? ""
                out.append("### \(sender)\(ts)")
                out.append("")
            }
            if !msg.body.isEmpty {
                out.append(msg.body)
                out.append("")
            }
            for att in msg.attachments {
                let encoded = att.relativePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? att.relativePath
                if att.isImage {
                    out.append("![\(att.originalName)](\(encoded))")
                } else if att.isVideo {
                    out.append("- 视频：[\(att.originalName)](\(encoded))")
                } else {
                    out.append("- 附件：[\(att.originalName)](\(encoded))")
                }
                out.append("")
            }
        }

        if !unreferencedMedia.isEmpty {
            out.append("---")
            out.append("")
            out.append("## 附件与图片")
            out.append("")
            for att in unreferencedMedia {
                let encoded = att.relativePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? att.relativePath
                if att.isImage {
                    out.append("![\(att.originalName)](\(encoded))")
                } else {
                    out.append("- [\(att.originalName)](\(encoded))")
                }
                out.append("")
            }
        }

        return out.joined(separator: "\n")
    }

    // MARK: - HTML Generation (for crisp A4 Paginated PDF)

    private static func senderAccentColor(_ sender: String) -> String {
        let palette = [
            "#0f766e", "#1d4ed8", "#7c3aed", "#b45309",
            "#be123c", "#047857", "#4338ca", "#0369a1"
        ]
        var hash = 0
        for scalar in sender.unicodeScalars {
            hash = (hash &* 31) &+ Int(scalar.value)
        }
        return palette[abs(hash) % palette.count]
    }

    private static func senderInitial(_ sender: String) -> String {
        let cleaned = sender.trimmingCharacters(in: CharacterSet(charactersIn: " ·•-_@#"))
        if let first = cleaned.first {
            return String(first).uppercased()
        }
        if let first = sender.first {
            return String(first).uppercased()
        }
        return "微"
    }

    private static func buildHTML(
        title: String,
        messages: [ChatMessage],
        unreferencedMedia: [MediaAttachment]
    ) -> String {
        let exportedAt = posixTimestampString(Date(), format: "yyyy-MM-dd HH:mm")

        let totalImages = messages.flatMap(\.attachments).filter(\.isImage).count
            + unreferencedMedia.filter(\.isImage).count

        var bodyHTML = ""

        for msg in messages {
            bodyHTML += "<article class=\"msg\">\n"
            if let sender = msg.sender {
                let color = senderAccentColor(sender)
                let initial = senderInitial(sender)
                bodyHTML += "  <div class=\"msg-meta\">\n"
                bodyHTML += "    <span class=\"avatar\" style=\"background:\(color)\">\(escapeHTML(initial))</span>\n"
                bodyHTML += "    <span class=\"sender\">\(escapeHTML(sender))</span>\n"
                if let ts = msg.timestamp {
                    bodyHTML += "    <span class=\"time\">\(escapeHTML(ts))</span>\n"
                }
                bodyHTML += "  </div>\n"
            }
            if !msg.body.isEmpty {
                bodyHTML += "  <div class=\"msg-body\">\(formatBodyHTML(msg.body))</div>\n"
            }
            for att in msg.attachments {
                bodyHTML += renderAttachmentHTML(att)
            }
            bodyHTML += "</article>\n"
        }

        if !unreferencedMedia.isEmpty {
            bodyHTML += "<section class=\"media-section\">\n"
            if !messages.isEmpty {
                bodyHTML += "  <h2>其他附件与图片</h2>\n"
            }
            for att in unreferencedMedia {
                bodyHTML += "<div class=\"standalone-att\">" + renderAttachmentHTML(att) + "</div>\n"
            }
            bodyHTML += "</section>\n"
        }

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8" />
        <title>\(escapeHTML(title))</title>
        <style>
          @page {
            size: A4;
            margin: 14mm 12mm;
          }
          * {
            box-sizing: border-box;
          }
          body {
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", "Helvetica Neue", sans-serif;
            font-size: 13px;
            line-height: 1.65;
            color: #1f2329;
            background: #ffffff;
            margin: 0;
            padding: 0;
            -webkit-print-color-adjust: exact;
            print-color-adjust: exact;
          }
          .doc-header {
            padding: 14px 18px;
            margin-bottom: 16px;
            border-radius: 10px;
            background: #f4f6f9;
            border: 1px solid #e4e8f0;
          }
          .doc-header h1 {
            font-size: 16.5px;
            font-weight: 600;
            margin: 0 0 4px 0;
            color: #111827;
          }
          .doc-meta {
            font-size: 11.5px;
            color: #6b7280;
            font-variant-numeric: tabular-nums;
          }
          .msg {
            padding: 11px 14px;
            margin-bottom: 10px;
            border-radius: 9px;
            background: #fafbfc;
            border: 1px solid #ebeff5;
            break-inside: avoid;
            page-break-inside: avoid;
          }
          .msg-meta {
            display: flex;
            align-items: center;
            gap: 8px;
            margin-bottom: 6px;
          }
          .avatar {
            display: inline-flex;
            align-items: center;
            justify-content: center;
            width: 20px;
            height: 20px;
            border-radius: 5px;
            color: #ffffff;
            font-size: 11px;
            font-weight: 600;
            flex-shrink: 0;
          }
          .sender {
            font-weight: 600;
            color: #111827;
            font-size: 13px;
          }
          .time {
            font-size: 11px;
            color: #8c959f;
            font-variant-numeric: tabular-nums;
            margin-left: auto;
          }
          .msg-body {
            white-space: pre-wrap;
            word-break: break-word;
            overflow-wrap: anywhere;
            color: #1f2329;
            padding-left: 28px;
          }
          .msg-body a {
            color: #2563eb;
            text-decoration: underline;
          }
          .att-image-wrap {
            margin-top: 8px;
            padding-left: 28px;
            break-inside: avoid;
            page-break-inside: avoid;
          }
          .att-image-wrap img {
            display: block;
            max-width: 100%;
            max-height: 170mm;
            width: auto;
            height: auto;
            border-radius: 6px;
            border: 1px solid #e5e7eb;
          }
          .att-file {
            margin-top: 8px;
            margin-left: 28px;
            padding: 7px 11px;
            border-radius: 6px;
            background: #eef2ff;
            border: 1px solid #dbe4ff;
            color: #3730a3;
            font-size: 12px;
            display: inline-block;
          }
          .media-section {
            margin-top: 16px;
          }
          .media-section h2 {
            font-size: 14px;
            font-weight: 600;
            color: #374151;
            margin: 0 0 10px 0;
            padding-bottom: 4px;
            border-bottom: 1px solid #e5e7eb;
          }
          .standalone-att {
            margin-bottom: 12px;
            break-inside: avoid;
            page-break-inside: avoid;
          }
          .standalone-att .att-image-wrap,
          .standalone-att .att-file {
            padding-left: 0;
            margin-left: 0;
          }
        </style>
        </head>
        <body>
          <header class="doc-header">
            <h1>\(escapeHTML(title))</h1>
            <div class="doc-meta">导出时间：\(exportedAt) · 消息：\(messages.count) 条 · 图片：\(totalImages) 张</div>
          </header>
          <main>
            \(bodyHTML)
          </main>
        </body>
        </html>
        """
    }

    private static func formatBodyHTML(_ text: String) -> String {
        let escaped = escapeHTML(text)
        // Linkify http(s) URLs cleanly
        guard let regex = try? NSRegularExpression(pattern: #"(https?://[^\s<>&"]+)"#) else {
            return escaped
        }
        let ns = escaped as NSString
        let range = NSRange(location: 0, length: ns.length)
        return regex.stringByReplacingMatches(
            in: escaped,
            range: range,
            withTemplate: "<a href=\"$1\">$1</a>"
        )
    }

    private static func renderAttachmentHTML(_ att: MediaAttachment) -> String {
        let encoded = att.relativePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? att.relativePath
        if att.isImage {
            return """
              <div class="att-image-wrap">
                <img src="\(encoded)" alt="\(escapeHTML(att.originalName))" />
              </div>
            """
        } else if att.isVideo {
            return """
              <div class="att-file">🎬 视频：\(escapeHTML(att.originalName))</div>
            """
        } else {
            return """
              <div class="att-file">📎 附件：\(escapeHTML(att.originalName))</div>
            """
        }
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
