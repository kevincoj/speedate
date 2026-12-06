import CoreGraphics
import CoreText
import Foundation

/// Loading the text reader and word rules before a capture, so the read isn't slow.
/// The system lets the reader cool down within seconds of not being used (measured 2026-12-02: a first read after
/// 15 s idle takes ~400 ms instead of ~120 ms), so the app warms it at launch and again as soon as ⇧⌘E is pressed,
/// while you drag. A blank picture isn't enough: the reader only loads fully when it sees text, large and small.
public extension TextReader {
    /// Reads two sample pictures and finds their events once, on the calling thread (~300–500 ms when cold).
    static func warmUp() {
        let extractor = CaptureExtractor()  // its own copy: never shared with a capture
        let lines = ["Warm up: study group tmr 4pm in Powell Library", "Quiz 2: 9:00 am - 9:50 am Wednesday, October 21"]
        for (size, width) in [(20.0, 640.0), (13.0, 420.0)] {
            guard let image = samplePicture(lines, fontSize: size, width: width) else { continue }
            _ = extractor.extract((try? read(image)) ?? [])
        }
    }

    /// Black text on white at 2× (Retina), like a small screenshot of a web page or PDF.
    static func samplePicture(_ lines: [String], fontSize: Double = 20, width: Double = 640) -> CGImage? {
        let scale = 2.0, lineHeight = fontSize * 1.7
        let height = max(160 * fontSize / 20, 24 + Double(lines.count) * lineHeight + 16)
        guard let ctx = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width * scale, height: height * scale))
        let font = CTFontCreateWithName("Helvetica" as CFString, fontSize * scale, nil)
        for (i, text) in lines.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
            ]))
            ctx.textPosition = CGPoint(x: 20 * scale, y: (height - 24 - Double(i) * lineHeight - fontSize) * scale)
            CTLineDraw(line, ctx)
        }
        return ctx.makeImage()
    }
}
