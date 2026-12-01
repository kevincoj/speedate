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

    /// What the app does with a capture: load the image, then delete the file at once (the image is never kept).
    public static func loadAndRemove(_ url: URL) -> CGImage? {
        let image = load(url)
        try? FileManager.default.removeItem(at: url)
        return image
    }

    /// Loads the picture fully into memory. (By default macOS only reads the pixels from the file later, when they're
    /// first used, so a file deleted in between reads as blank: that was the "No text found" bug.)
    public static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: true] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        // Copy the pixels so nothing still points at the file.
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage() ?? image
    }
}
