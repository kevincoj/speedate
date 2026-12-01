import CoreGraphics
import Foundation
import Vision

/// Reads the text in an image on this Mac with Apple's built-in text recognition. Nothing leaves the Mac.
public enum TextReader {
    public enum Level: String, Sendable {
        case fast, accurate
    }

    /// The level the app uses (chosen by measuring both on the stand-in screenshots; see scripts/check.sh).
    public static let defaultLevel: Level = .accurate

    /// Lines of text with their positions (pixels, origin at the top left).
    public static func read(_ image: CGImage, level: Level = defaultLevel) throws -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level == .fast ? .fast : .accurate
        request.usesLanguageCorrection = level == .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

        let w = Double(image.width), h = Double(image.height)
        return (request.results ?? []).compactMap { obs in
            guard let text = obs.topCandidates(1).first?.string else { return nil }
            let box = obs.boundingBox  // normalized, origin at the bottom left
            return OCRLine(text: text, x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
        }
    }

    /// Loads the recognizer once (at launch) so the first capture isn't slow.
    public static func warmUp() {
        let size = 64
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = ctx.makeImage() else { return }
        _ = try? read(image)
    }

    public static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
