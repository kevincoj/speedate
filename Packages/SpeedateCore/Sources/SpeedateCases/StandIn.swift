import CoreGraphics
import CoreText
import Foundation
import ImageIO
import SpeedateCore
import UniformTypeIdentifiers

/// Draws a capture case as a stand-in screenshot (black text on white, at 2× like a Retina screen).
public enum StandIn {
    public static let scale = 2.0

    public static func render(_ c: CaptureCases.Case) -> CGImage {
        if c.style == "terminal" { return renderTerminal(c) }
        let lines = CaptureCases.layout(c.text, wrapCells: c.wrapCells)
        let width = max(480, (lines.map { $0.x + $0.width }.max() ?? 0) + 60)
        let height = max(160, (lines.map(\.maxYForDrawing).max() ?? 0) + 40)
        let ctx = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width * scale, height: height * scale))
        for line in lines {
            let size = line.height * 0.8 * scale
            let font = CTFontCreateWithName((line.height >= 20 ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
            let attributed = NSAttributedString(string: line.text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.1, green: 0.1, blue: 0.12, alpha: 1),
            ])
            let ctLine = CTLineCreateWithAttributedString(attributed)
            // CoreGraphics counts from the bottom; the layout counts from the top.
            ctx.textPosition = CGPoint(x: line.x * scale, y: (height - line.y - line.height * 0.8) * scale)
            CTLineDraw(ctLine, ctx)
        }
        return ctx.makeImage()!
    }

    /// A small terminal at native 1× resolution, with no Retina enlargement.
    private static func renderTerminal(_ c: CaptureCases.Case) -> CGImage {
        let font = CTFontCreateWithName("Menlo" as CFString, 10, nil)
        let foreground = CGColor(gray: 0.8, alpha: 1)
        let lines = c.text.map { raw in
            // [n] is layout metadata, never part of the screenshot's text.
            let text = raw.replacingOccurrences(of: #"^\s*\[\d+(?:\.\d+)?\]\s*"#, with: "", options: .regularExpression)
            return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): foreground,
            ]))
        }
        let margin = 4.0
        let pitch = 11.8
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let width = Int(ceil(2 * margin + (lines.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 0)))
        let height = Int(ceil(2 * margin + Double(max(0, lines.count - 1)) * pitch + ascent + descent))
        let ctx = CGContext(data: nil, width: max(1, width), height: max(1, height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.06, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (index, line) in lines.enumerated() {
            ctx.textPosition = CGPoint(x: margin, y: Double(height) - margin - ascent - Double(index) * pitch)
            CTLineDraw(line, ctx)
        }
        return ctx.makeImage()!
    }

    public static func save(_ image: CGImage, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}

private extension OCRLine {
    var maxYForDrawing: Double { y + height }
}
