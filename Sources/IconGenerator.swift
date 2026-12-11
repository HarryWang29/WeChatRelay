import AppKit
import Foundation

struct IconSpec {
    let name: String
    let topColor: NSColor
    let bottomColor: NSColor
    let symbolName: String
    let badgeText: String?
}

func renderIconPNG(spec: IconSpec, size: Int) throws -> Data {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "IconGen", code: 10)
    }
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
        NSGraphicsContext.restoreGraphicsState()
        throw NSError(domain: "IconGen", code: 11)
    }
    NSGraphicsContext.current = ctx
    defer { NSGraphicsContext.restoreGraphicsState() }

    let s = CGFloat(size)
    let inset = s * 0.08
    let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225

    // Subtle drop shadow
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.015)
    shadow.shadowBlurRadius = s * 0.03
    shadow.set()

    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    if let gradient = NSGradient(starting: spec.topColor, ending: spec.bottomColor) {
        gradient.draw(in: path, angle: -90)
    }

    // Clear shadow for foreground
    NSShadow().set()

    // Subtle inner highlight border
    NSColor.white.withAlphaComponent(0.18).setStroke()
    path.lineWidth = max(1.0, s * 0.012)
    path.stroke()

    if let badge = spec.badgeText {
        // Document shape + crisp label (for PDF icon)
        let docW = rect.width * 0.56
        let docH = rect.height * 0.66
        let docX = rect.midX - docW / 2
        let docY = rect.midY - docH / 2
        let fold = docW * 0.26

        let docPath = NSBezierPath()
        let corner = docW * 0.12
        docPath.move(to: NSPoint(x: docX + corner, y: docY))
        docPath.line(to: NSPoint(x: docX + docW - corner, y: docY))
        docPath.curve(
            to: NSPoint(x: docX + docW, y: docY + corner),
            controlPoint1: NSPoint(x: docX + docW, y: docY),
            controlPoint2: NSPoint(x: docX + docW, y: docY)
        )
        docPath.line(to: NSPoint(x: docX + docW, y: docY + docH - fold))
        docPath.line(to: NSPoint(x: docX + docW - fold, y: docY + docH))
        docPath.line(to: NSPoint(x: docX + corner, y: docY + docH))
        docPath.curve(
            to: NSPoint(x: docX, y: docY + docH - corner),
            controlPoint1: NSPoint(x: docX, y: docY + docH),
            controlPoint2: NSPoint(x: docX, y: docY + docH)
        )
        docPath.line(to: NSPoint(x: docX, y: docY + corner))
        docPath.curve(
            to: NSPoint(x: docX + corner, y: docY),
            controlPoint1: NSPoint(x: docX, y: docY),
            controlPoint2: NSPoint(x: docX, y: docY)
        )
        docPath.close()

        NSColor.white.withAlphaComponent(0.96).setFill()
        docPath.fill()

        // Folded corner
        let foldPath = NSBezierPath()
        foldPath.move(to: NSPoint(x: docX + docW - fold, y: docY + docH))
        foldPath.line(to: NSPoint(x: docX + docW - fold, y: docY + docH - fold))
        foldPath.line(to: NSPoint(x: docX + docW, y: docY + docH - fold))
        foldPath.close()
        spec.bottomColor.withAlphaComponent(0.32).setFill()
        foldPath.fill()

        // Red ribbon banner with text
        let pillW = docW * 0.84
        let pillH = docH * 0.34
        let pillRect = NSRect(
            x: rect.midX - pillW / 2,
            y: docY + docH * 0.18,
            width: pillW,
            height: pillH
        )
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillH * 0.24, yRadius: pillH * 0.24)
        spec.bottomColor.setFill()
        pillPath.fill()

        let fontSize = pillH * 0.62
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .heavy),
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: badge, attributes: attrs)
        let textSize = str.size()
        str.draw(at: NSPoint(
            x: pillRect.midX - textSize.width / 2,
            y: pillRect.midY - textSize.height / 2 - fontSize * 0.03
        ))
    } else if let symbol = NSImage(systemSymbolName: spec.symbolName, accessibilityDescription: nil) {
        let cfg = NSImage.SymbolConfiguration(pointSize: rect.width * 0.48, weight: .semibold)
            .applying(.init(paletteColors: [.white]))
        let configured = symbol.withSymbolConfiguration(cfg) ?? symbol
        let symSize = configured.size
        let targetW = min(rect.width * 0.64, symSize.width)
        let scale = targetW / max(1, symSize.width)
        let drawW = symSize.width * scale
        let drawH = symSize.height * scale
        let drawRect = NSRect(
            x: rect.midX - drawW / 2,
            y: rect.midY - drawH / 2,
            width: drawW,
            height: drawH
        )
        configured.draw(in: drawRect)
    }

    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 12)
    }
    return png
}

func appendBigEndianUInt32(_ data: inout Data, _ value: UInt32) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

func buildICNS(spec: IconSpec, outDir: URL) throws {
    let entries: [(String, Int)] = [
        ("icp4", 16),
        ("ic11", 32),
        ("icp5", 32),
        ("ic12", 64),
        ("ic07", 128),
        ("ic13", 256),
        ("ic08", 256),
        ("ic14", 512),
        ("ic09", 512),
        ("ic10", 1024),
    ]

    var chunks = Data()
    for (tag, px) in entries {
        let png = try renderIconPNG(spec: spec, size: px)
        chunks.append(tag.data(using: .ascii)!)
        appendBigEndianUInt32(&chunks, UInt32(8 + png.count))
        chunks.append(png)
    }

    var icns = Data()
    icns.append("icns".data(using: .ascii)!)
    appendBigEndianUInt32(&icns, UInt32(8 + chunks.count))
    icns.append(chunks)

    let icnsURL = outDir.appendingPathComponent("\(spec.name).icns")
    try icns.write(to: icnsURL)
}

let args = CommandLine.arguments
let outDir = URL(fileURLWithPath: args.count > 1 ? args[1] : ".")
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let specs = [
    IconSpec(
        name: "HostIcon",
        topColor: NSColor(calibratedRed: 0.10, green: 0.72, blue: 0.56, alpha: 1),
        bottomColor: NSColor(calibratedRed: 0.05, green: 0.50, blue: 0.42, alpha: 1),
        symbolName: "arrow.triangle.branch",
        badgeText: nil
    ),
    IconSpec(
        name: "PDFIcon",
        topColor: NSColor(calibratedRed: 0.92, green: 0.25, blue: 0.28, alpha: 1),
        bottomColor: NSColor(calibratedRed: 0.72, green: 0.11, blue: 0.18, alpha: 1),
        symbolName: "doc.richtext",
        badgeText: "PDF"
    ),
    IconSpec(
        name: "AIIcon",
        topColor: NSColor(calibratedRed: 0.36, green: 0.42, blue: 0.98, alpha: 1),
        bottomColor: NSColor(calibratedRed: 0.22, green: 0.22, blue: 0.78, alpha: 1),
        symbolName: "sparkles",
        badgeText: nil
    ),
]

for spec in specs {
    try buildICNS(spec: spec, outDir: outDir)
    print("Generated \(spec.name).icns")
}
