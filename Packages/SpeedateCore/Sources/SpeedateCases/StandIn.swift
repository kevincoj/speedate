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
        let lines = CaptureCases.layout(c.text)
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
