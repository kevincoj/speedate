import Foundation

public struct LocationMatch: Equatable, Sendable {
    /// What to remove from the text (including a leading "at"/"in"/"@").
    public var range: NSRange
    public var value: String
    public var confidence: Confidence
}

/// Finds a place in text with simple patterns. Leaves it empty when nothing matches.
public enum LocationFinder {
    private static let placeWords = "hall|room|rm|park|center|centre|building|bldg|library|lab|auditorium|gym|caf[eé]|theater|theatre|field|plaza|quad|commons|lounge|stadium|pavilion|court|square|studio|house"

    private static let at = Patterns.regex(#"@\s*([^,;@\n]+?)\s*(?=$|[,;\n]|\s@)"#)

    private static let placeWithSuffix = Patterns.regex(
        #"\b(?:at|in)\s+((?:[\w'’.&-]+\s+){0,4}?(?:\#(placeWords))\b(?:\s+[A-Za-z]?\d{1,4}[A-Za-z]?\b)?)"#
    )

    private static let roomWord = Patterns.regex(#"(?:\b(?:at|in)\s+)?\b((?:room|rm\.?)\s*#?\s*[A-Za-z]?\d{1,4}[A-Za-z]?)\b"#)

    /// "in Royce 190" / "at Kaplan 169": a building and room number after "in"/"at".
    private static let buildingAfterPreposition = Patterns.regex(#"\b(?:at|in)\s+([A-Za-z]{2,12}\.?\s?\d{2,4}[A-Za-z]?)\b"#)

    /// "MS 6229", "Boelter 3400": a word followed by a 4-digit room number.
    /// (Three-digit numbers are left alone so course codes like "CS 161" aren't taken for rooms.)
    private static let buildingRoom = Patterns.regex(#"\b([A-Za-z]{2,12}\.?\s?\d{4}[A-Za-z]?)\b"#)

    /// "at Starbucks", "at Sunset Grill": capitalized words after "at" (a guess).
    private static let capitalizedAfterAt = Patterns.regex(
        #"\bat\s+((?:[A-Z][\w'’&.-]*)(?:\s+(?:of\s+)?[A-Z][\w'’&.-]*){0,3})"#, caseInsensitive: false
    )

    private static let notBuildings: Set<String> = [
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "january", "february", "march", "april", "june", "july", "august", "september", "october",
        "november", "december", "year", "fall", "spring", "summer", "winter", "class", "due", "by",
    ]

    private static let addressDetector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue)

    public static func find(in text: String) -> LocationMatch? {
        if let m = at.firstMatch(in: text) {
            return LocationMatch(range: m.range, value: tidy(text.substring(m.range(at: 1))), confidence: .confident)
        }
        if let m = placeWithSuffix.firstMatch(in: text) {
            return LocationMatch(range: m.range, value: tidy(text.substring(m.range(at: 1))), confidence: .confident)
        }
        if let m = roomWord.firstMatch(in: text) {
            return LocationMatch(range: m.range, value: tidy(text.substring(m.range(at: 1))), confidence: .confident)
        }
        for regex in [buildingAfterPreposition, buildingRoom] {
            for m in regex.allMatches(in: text) {
                let value = text.substring(m.range(at: 1))
                let word = value.prefix { $0.isLetter }.lowercased()
                guard !notBuildings.contains(word) else { continue }
                return LocationMatch(range: m.range, value: tidy(value), confidence: .confident)
            }
        }
        if let m = addressDetector.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)) {
            return LocationMatch(range: m.range, value: text.substring(m.range).trimmingCharacters(in: .whitespaces), confidence: .confident)
        }
        if let m = capitalizedAfterAt.firstMatch(in: text) {
            return LocationMatch(range: m.range, value: tidy(text.substring(m.range(at: 1))), confidence: .guess)
        }
        return nil
    }

    /// "ms 6229" → "MS 6229", "sunset park" → "Sunset Park"; mixed-case text is left as typed.
    static func tidy(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
        guard s == s.lowercased() else { return s }
        return s.split(separator: " ").map { word -> String in
            let w = String(word)
            if w.count <= 3, w.allSatisfy(\.isLetter) { return w.uppercased() }
            return w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }
}
