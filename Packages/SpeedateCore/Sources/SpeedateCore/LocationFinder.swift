import Foundation

public struct LocationMatch: Equatable, Sendable {
    /// What to remove from the text (including a leading "at"/"in"/"@").
    public var range: NSRange
    public var value: String
    public var confidence: Confidence
}

/// Finds a place in text with simple patterns. Leaves it empty when nothing matches.
public enum LocationFinder {
    static let placeWordList = [
        "hall", "room", "rm", "park", "center", "centre", "building", "bldg", "library", "lab", "lounge",
        "ballroom", "auditorium", "gym", "cafe", "café", "theater", "theatre", "field", "plaza", "quad",
        "commons", "stadium", "pavilion", "court", "square", "studio", "house", "salon", "arena", "pool",
    ]
    private static let placeWords = placeWordList.joined(separator: "|")

    /// A room number: 1–4 digits with an optional letter ("166", "3400A", "B12").
    private static let room = #"[A-Za-z]?\d{1,4}[A-Za-z]?"#
    /// A word in a place name; never a preposition (so "at 5pm at royce hall" doesn't become "At Royce Hall").
    private static let word = #"(?!(?:at|in|on|by)\b)[A-Za-z][\w'’.&-]*"#

    private static let at = Patterns.regex(#"@\s*([^,;@\n]+?)\s*(?=$|[,;\n]|\s@)"#)

    /// "at Sunset Park", "in the Ackerman Grand Ballroom 2": up to four words before the place word.
    private static let placeAfterPreposition = Patterns.regex(
        #"\b(?:at|in)\s+((?:\#(word) ){0,4}?(?:\#(placeWords))\b(?: \#(room)\b)?)"#
    )

    /// Place words that name a building on their own ("Royce Hall"). Weaker ones ("park", "lab", "room")
    /// also appear in names and phrases ("Sam Park", "physics lab"), so without "at"/"in" they need a room number.
    private static let strongPlaceWords = ["hall", "building", "bldg", "center", "centre", "library", "ballroom", "lounge",
                                           "auditorium", "theater", "theatre", "gym", "field", "stadium", "pavilion", "plaza",
                                           "quad", "commons", "arena"].joined(separator: "|")

    /// "dodd hall 166", "boelter hall", "kinsey lab 1240": a building name and a place word. Weak place words need a
    /// 3–4 digit room, since "lab 3" or "room 2" in a title is usually an assignment or a name, not a place.
    private static let buildingPlace = Patterns.regex(
        #"\b(\#(word) (?:(?:\#(strongPlaceWords))\b(?: \#(room)\b)?|(?:\#(placeWords)) [A-Za-z]?\d{3,4}[A-Za-z]?\b))"#
    )

    private static let roomWord = Patterns.regex(#"(?:\b(?:at|in)\s+)?\b((?:room|rm\.?)\s*#?\s*\#(room))\b"#)

    /// "in Royce 190" / "at Kaplan 169": a building and room number after "in"/"at".
    private static let buildingAfterPreposition = Patterns.regex(#"\b(?:at|in)\s+([A-Za-z]{2,12}\.?\s?\#(room))\b"#)

    /// "MS 6229", "Boelter 3400": a word followed by a 4-digit room number.
    /// (Shorter numbers are left alone here so course codes like "CS 161" aren't taken for rooms.)
    private static let buildingRoom = Patterns.regex(#"\b([A-Za-z]{2,12}\.?\s?\d{4}[A-Za-z]?)\b"#)

    /// The text right after the date: "fri 7pm ackerman ballroom" → "ackerman ballroom".
    /// It must be short and end in a place word (plus optional room), or be "building room" ("ms 6229").
    private static let trailingSegment = Patterns.regex(#"^[\s,]*(?:(?:at|in)\s+)?([^,;.!?\n]+?)\s*(?=$|[,;.!?\n]|\s(?:with|for|about|re|to)\b)"#)
    /// The whole text is a place name: "Royce Hall", "Student Activities Center", "Boelter Lab 2444".
    /// Weak place words (lab, room, park) need a 3–4 digit room, so "physics lab", "Lab 6" and "study room" aren't.
    private static let wholePlaceName = Patterns.regex(
        #"^(?:(?:\#(word) ){1,3}(?:\#(strongPlaceWords))(?: \#(room))?|(?:\#(word) ){0,3}(?:\#(placeWords)) [A-Za-z]?\d{3,4}[A-Za-z]?)$"#
    )

    /// The whole text names a place (tidied), or nil.
    public static func placeName(_ text: String) -> String? {
        let t = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard wholePlaceName.matches(in: t), !notAPlaceStart.matches(in: t) else { return nil }
        return tidy(t)
    }

    private static let endsWithPlace = Patterns.regex(#"^(?:\#(word) ){0,3}(?:\#(placeWords))(?: \#(room))?$"#)
    private static let buildingAndRoom = Patterns.regex(#"^(\#(word))\.? ?(\#(room))$"#)
    /// Trailing text starting with these is about the event, not a place ("with the park family", "to discuss lab 3").
    private static let notAPlaceStart = Patterns.regex(#"^(?:with|w/|for|about|re|to|bring|discuss|regarding|and|the|a|an|my|our|your)\b"#)

    /// "at Starbucks", "at Sunset Grill": capitalized words after "at" (a guess).
    private static let capitalizedAfterAt = Patterns.regex(
        // A few spaces at most: a long gap is a removed date ("at 11:59 PM. Upload …"), not the place's start.
        #"\bat\s{1,3}((?:[A-Z][\w'’&.-]*)(?:\s+(?:of\s+)?[A-Z][\w'’&.-]*){0,3})"#, caseInsensitive: false
    )

    private static let notBuildings: Set<String> = [
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "january", "february", "march", "april", "june", "july", "august", "september", "october",
        "november", "december", "year", "fall", "spring", "summer", "winter", "class", "due", "by",
        "for", "with", "about", "to", "at", "in", "on", "the", "and", "of", "hw", "ps", "pset", "ch",
        "chapter", "week", "wk", "lecture", "lec", "unit", "part", "problem", "set", "quiz", "exam",
        "page", "pages", "pg", "pp", "bring", "need", "about", "re", "w",
        "midterm", "final", "homework", "assignment", "project", "lab", "section", "disc", "math", "cs",
        "then", "also", "plus", "next", "or",  // connectors: "then gym" isn't a building named "Then"
    ]

    private static let addressDetector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue)

    /// - Parameter afterDate: where the date phrase ends; text after it may be a place with no "at".
    public static func find(in text: String, afterDate: Int? = nil) -> LocationMatch? {
        let ns = text as NSString
        func match(_ m: NSTextCheckingResult, group: Int = 1, offset: Int = 0, _ confidence: Confidence = .confident) -> LocationMatch {
            let r = NSRange(location: m.range.location + offset, length: m.range.length)
            return LocationMatch(range: r, value: tidy(ns.substring(with: NSRange(location: m.range(at: group).location + offset, length: m.range(at: group).length))), confidence: confidence)
        }

        if let m = at.firstMatch(in: text) { return match(m) }
        if let m = placeAfterPreposition.firstMatch(in: text) { return match(m) }

        // Text right after the date that names a place or ends in a room number.
        if let end = afterDate, end < ns.length {
            let tail = ns.substring(from: end)
            if let m = trailingSegment.firstMatch(in: tail) {
                let segment = tail.substring(m.range(at: 1)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !notAPlaceStart.matches(in: segment) {
                    if endsWithPlace.matches(in: segment) {
                        return match(m, offset: end)
                    }
                    if let b = buildingAndRoom.firstMatch(in: segment), !notBuildings.contains(segment.substring(b.range(at: 1)).lowercased()) {
                        // A 4-digit room is almost surely a room; "ua 123" might not be, so shorter ones are a guess.
                        let digits = segment.substring(b.range(at: 2)).filter(\.isNumber).count
                        return match(m, offset: end, digits == 4 ? .confident : .guess)
                    }
                }
            }
        }

        if let m = buildingPlace.allMatches(in: text).first(where: { !notBuildings.contains(text.substring($0.range(at: 1)).split(separator: " ")[0].lowercased()) }) {
            return match(m)
        }
        if let m = roomWord.firstMatch(in: text) { return match(m) }
        for regex in [buildingAfterPreposition, buildingRoom] {
            for m in regex.allMatches(in: text) {
                let w = text.substring(m.range(at: 1)).prefix { $0.isLetter }.lowercased()
                if !notBuildings.contains(w) { return match(m) }
            }
        }
        if let m = addressDetector.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            return LocationMatch(range: m.range, value: ns.substring(with: m.range).trimmingCharacters(in: .whitespaces), confidence: .confident)
        }
        if let m = capitalizedAfterAt.firstMatch(in: text) { return match(m, .guess) }
        return nil
    }

    private static let keepLowercase: Set<String> = ["the", "of", "and", "at", "on", "in", "for", "to", "with", "by"]

    /// "ms 6229" → "MS 6229", "dodd hall 166" → "Dodd Hall 166"; mixed-case text is left as typed.
    static func tidy(_ raw: String) -> String {
        let s = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
        // Leave it as typed if any word was deliberately capitalized ("Sunset Park"); room numbers like "3400A" don't count.
        let words = s.split(separator: " ").filter { $0.allSatisfy(\.isLetter) }
        guard words.allSatisfy({ $0 == $0.lowercased() }) else { return s }
        return s.split(separator: " ").enumerated().map { i, part -> String in
            let w = String(part)
            if i > 0, keepLowercase.contains(w) { return w }
            // Short letter-only words are usually building codes ("MS", "YRL"), unless they're place words ("lab", "gym").
            if !w.allSatisfy(\.isLetter) { return w }
            if w.count <= 3, !placeWordList.contains(w), !keepLowercase.contains(w) { return w.uppercased() }
            return w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }
}
