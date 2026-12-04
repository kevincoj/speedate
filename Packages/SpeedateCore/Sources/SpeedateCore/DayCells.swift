import CoreGraphics
import Foundation
import Vision

/// Class tables with a "Days" column (MW, TR, F…): the reader often misses a lone day letter ("T" not read at all,
/// "F" read as "Fl"), and without its day a weekly section reads as a one-off. Such a cell is read again on its own,
/// enlarged, and the day code it finds is put back. Only rows under a "Days" header whose cell is missing or garbled.
enum DayCells {
    private static let header = try! NSRegularExpression(pattern: #"^days\b"#, options: [.caseInsensitive])
    private static let startsWithTime = try! NSRegularExpression(
        pattern: #"^\d{1,2}(?::\d{2})?\s*(?:[ap]\.?m\.?)?\s*[-–—]\s*\d{1,2}"#, options: [.caseInsensitive])
    private static let timeHeader = try! NSRegularExpression(pattern: #"^times?$"#, options: [.caseInsensitive])
    /// MW, TR, MWF, T, F, TuTh, Sa…
    private static let code = try! NSRegularExpression(pattern: #"^(?:Th|Tu|Sa|Su|M|T|W|R|F|S|U)+$"#)

    static func isCode(_ s: String) -> Bool {
        code.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
    private static func matches(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    static func fill(_ lines: [OCRLine], image: CGImage) -> [OCRLine] {
        // A "Days" heading with a "Time" heading on the same row (or "Days Time" read as one).
        let headers = lines.filter { h in
            matches(header, h.text) && (h.text.range(of: #"(?i)\btimes?\b"#, options: .regularExpression) != nil
                || lines.contains { o in abs(o.y - h.y) < h.height * 0.6 && o.x > h.x && matches(timeHeader, o.text) })
        }
        guard !headers.isEmpty else { return lines }
        // The doubtful cells, collected first and then read together (so many empty cells can't crowd out a missed letter).
        var cells: [(rect: CGRect, inCell: [(Int, OCRLine)], left: Double, right: Double, time: OCRLine)] = []
        for (i, time) in lines.enumerated() where matches(startsWithTime, time.text) {
            // The nearest "Days" header above whose column this time sits next to.
            // Only a "Time" heading may sit between the two on the heading row.
            guard let head = headers.filter({ h in
                h.y < time.y && time.x > h.x - 4 && !lines.contains { o in
                    abs(o.y - h.y) < h.height * 0.6 && o.x > h.x + h.width - 2 && o.x < time.x - 4 && !matches(timeHeader, o.text)
                }
            }).max(by: { $0.y < $1.y }) else { continue }
            let left = head.x - 0.6 * head.height, right = time.x - 1
            guard right - left > 4 else { continue }
            // What's already read in that cell on this row.
            let inCell = lines.enumerated().filter { j, l in
                j != i && l.x >= left - 2 && l.x < right && min(l.y + l.height, time.y + time.height) - max(l.y, time.y) > 0.3 * time.height
            }
            // Only an empty cell or a code with a stray mark ("Fl"); "Mon", "T/Th" or a count is read fine already.
            if !inCell.allSatisfy({ !isCode($0.1.text) && cleaned($0.1.text) != nil }) { continue }
            // A Days column where no row has a code isn't in use (online/TBA sections): leave it.
            let columnHasCodes = lines.contains { l in
                // A cell of its own ("MW"), or a longer piece running across the column ("Not Applicable MWF 1pm-…").
                l.y > head.y && l.x < right && l.x + l.width > left && l.text.split(separator: " ").contains { isCode(String($0)) }
            }
            guard columnHasCodes else { continue }
            let rect = CGRect(x: left, y: time.y - 0.4 * time.height, width: right - left, height: time.height * 1.8)
            cells.append((rect, inCell, left, right, time))
        }
        guard !cells.isEmpty else { return lines }
        // No one size reads every lone letter (measured on real study lists): up to 4 sizes, each one read of all cells still open.
        var found = [String?](repeating: nil, count: cells.count)
        for scale in [2.5, 4.0, 3.0, 5.0] {
            let open = cells.indices.filter { found[$0] == nil }
            if open.isEmpty { break }
            let texts = rereadTogether(open.map { cells[$0].rect }, in: image, scale: scale)
            for (k, index) in open.enumerated() { found[index] = texts[k] }
        }
        var removed = Set<Int>()
        var added: [OCRLine] = []
        for (index, cell) in cells.enumerated() {
            guard let code = found[index] ?? cell.inCell.lazy.compactMap({ cleaned($0.1.text) }).first else { continue }
            removed.formUnion(cell.inCell.map(\.0))
            added.append(OCRLine(text: code, x: cell.left + 2, y: cell.time.y,
                                 width: min(cell.right - cell.left - 4, Double(code.count) * cell.time.height * 0.7), height: cell.time.height))
        }
        if added.isEmpty { return lines }
        return lines.enumerated().filter { !removed.contains($0.0) }.map(\.1) + added
    }

    /// "Fl", "F|", "TR1": a day code with a stray mark after it.
    private static func cleaned(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "l|I1!.,'` "))
        return isCode(t) ? t : nil
    }

    /// The cells stacked on white, enlarged, with room between them, read in one go; each gets the day code read in its band.
    private static func rereadTogether(_ rects: [CGRect], in image: CGImage, scale: Double) -> [String?] {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let crops = rects.map { image.cropping(to: $0.integral.intersection(bounds)) }
        let pad = 20, gap = 40
        let bandHeights = crops.map { Int(Double($0?.height ?? 1) * scale) }
        let width = (crops.map { Int(Double($0?.width ?? 1) * scale) }.max() ?? 1) + 2 * pad
        let height = bandHeights.reduce(0, +) + gap * max(0, crops.count - 1) + 2 * pad
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return rects.map { _ in nil } }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        // Bands from the top (CoreGraphics counts from the bottom).
        var bands: [ClosedRange<Double>] = []  // in Vision's normalized y, bottom = 0
        var top = pad
        for (k, crop) in crops.enumerated() {
            let h = bandHeights[k]
            if let crop {
                let w = Int(Double(crop.width) * scale)
                ctx.draw(crop, in: CGRect(x: pad, y: height - top - h, width: w, height: h))
            }
            bands.append(Double(height - top - h - gap / 2) / Double(height)...Double(height - top + gap / 2) / Double(height))
            top += h + gap
        }
        guard let big = ctx.makeImage() else { return rects.map { _ in nil } }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        try? VNImageRequestHandler(cgImage: big, options: [:]).perform([request])
        var result = [String?](repeating: nil, count: rects.count)
        for obs in request.results ?? [] {
            guard let text = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces),
                  let code = isCode(text) ? text : cleaned(text) else { continue }
            let mid = Double(obs.boundingBox.midY)
            if let k = bands.firstIndex(where: { $0.contains(mid) }), result[k] == nil { result[k] = code }
        }
        return result
    }
}
