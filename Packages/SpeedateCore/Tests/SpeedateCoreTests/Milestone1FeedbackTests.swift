import XCTest
@testable import SpeedateCore

/// Phrases from the milestone 1 hands-on test, with the results they must give.
final class Milestone1FeedbackTests: XCTestCase {
    let parser = QuickAddParser()
    let cal = Calendar.current
    var now: Date { Date() }

    private func parse(_ s: String) -> EventDraft { parser.parse(s, now: now, calendar: cal) }
    private func days(from a: Date, to b: Date) -> Int {
        cal.dateComponents([.day], from: cal.startOfDay(for: a), to: cal.startOfDay(for: b)).day!
    }

    // MARK: Building + place word + room

    func testBuildingNameBeforePlaceWord() {
        let d = parse("midterm in 2 days dodd hall 6969")
        XCTAssertEqual(d.title, "Midterm")
        XCTAssertEqual(d.location, "Dodd Hall 6969")
        XCTAssertTrue(d.isAllDay)
        XCTAssertEqual(days(from: now, to: d.start!), 2)
    }

    func testShortRoomNumber() {
        let d = parse("midterm in 2 days dodd hall 166")
        XCTAssertEqual(d.title, "Midterm")
        XCTAssertEqual(d.location, "Dodd Hall 166")
    }

    func testRoomNumberWithLetter() {
        let d = parse("review session fri 5pm dodd hall 3400A")
        XCTAssertEqual(d.title, "Review session")
        XCTAssertEqual(d.location, "Dodd Hall 3400A")
    }

    func testBuildingAndPlaceWordBeforeDate() {
        let d = parse("study group boelter hall 3400 thurs 6pm")
        XCTAssertEqual(d.title, "Study group")
        XCTAssertEqual(d.location, "Boelter Hall 3400")
    }

    // MARK: Place after the date, no "at"

    func testPlaceAfterDateWithoutAt() {
        let d = parse("club social fri 7pm ackerman ballroom")
        XCTAssertEqual(d.title, "Club social")
        XCTAssertEqual(d.location, "Ackerman Ballroom")
        XCTAssertEqual(cal.component(.weekday, from: d.start!), 6)
        XCTAssertEqual(cal.component(.hour, from: d.start!), 19)
    }

    func testRoomAfterDateWithoutAt() {
        let d = parse("tutoring mon 4pm kaplan 169")
        XCTAssertEqual(d.title, "Tutoring")
        XCTAssertEqual(d.location, "Kaplan 169")
    }

    func testTextAfterDateWithoutPlaceIsTitle() {
        let d = parse("call fri 3pm with sam")
        XCTAssertEqual(d.location, "")
        XCTAssertEqual(d.title, "Call with sam")
    }

    func testPlaceWordAloneIsNotTheWholeTitle() {
        let d = parse("physics lab tues 2pm")
        XCTAssertEqual(d.title, "Physics lab")
        XCTAssertEqual(d.location, "")
    }

    func testCommonPhraseWithPlaceWordIsTitle() {
        let d = parse("stop by the lab fri 2pm")
        XCTAssertEqual(d.title, "Stop by the lab")
        XCTAssertFalse(d.isDeadline)
    }

    // MARK: Shorthand

    func testTomorrowShorthands() {
        for word in ["tmr", "tmrw", "tmw"] {
            let d = parse("study session \(word) 4pm")
            XCTAssertEqual(d.title, "Study session", word)
            XCTAssertTrue(cal.isDateInTomorrow(d.start!), word)
            XCTAssertEqual(cal.component(.hour, from: d.start!), 16, word)
        }
    }

    func testTodayShorthand() {
        let d = parse("pick up package tdy 5pm")
        XCTAssertEqual(d.title, "Pick up package")
        XCTAssertTrue(cal.isDateInToday(d.start!))
        XCTAssertEqual(cal.component(.hour, from: d.start!), 17)
    }

    func testTonightShorthands() {
        for word in ["tn", "tonite"] {
            let d = parse("movie \(word)")
            XCTAssertEqual(d.title, "Movie", word)
            XCTAssertTrue(cal.isDateInToday(d.start!), word)
            XCTAssertFalse(d.isAllDay, word)
            XCTAssertEqual(d.dateConfidence, .guess, "“tonight” has no exact time: \(word)")
        }
    }

    func testNextWeekShorthand() {
        for phrase in ["review nxt wk", "review next week"] {
            let d = parse(phrase)
            XCTAssertEqual(d.title, "Review", phrase)
            XCTAssertTrue(d.isAllDay, phrase)
            XCTAssertEqual(d.dateConfidence, .guess, phrase)
            XCTAssertEqual(cal.component(.weekday, from: d.start!), 2, "Monday of next week: \(phrase)")
            let ahead = days(from: now, to: d.start!)
            XCTAssertTrue((1...7).contains(ahead), "\(phrase) is \(ahead) days ahead")
        }
    }

    func testWeekdayShorthands() {
        for (word, weekday) in [("thurs", 5), ("thur", 5), ("thu", 5), ("tues", 3), ("tue", 3), ("weds", 4)] {
            let d = parse("review \(word) 2pm")
            XCTAssertEqual(d.title, "Review", word)
            XCTAssertEqual(cal.component(.weekday, from: d.start!), weekday, word)
            XCTAssertEqual(cal.component(.hour, from: d.start!), 14, word)
        }
    }

    func testNotesKeepShorthandAsTyped() {
        let d = parse("study session tmr 4pm")
        XCTAssertTrue(d.notes.hasPrefix("study session tmr 4pm"))
    }

    // MARK: No time typed

    func testMeetingTomorrowIsAllDay() {
        let d = parse("meeting tomorrow")
        XCTAssertEqual(d.title, "Meeting")
        XCTAssertTrue(d.isAllDay)
        XCTAssertTrue(cal.isDateInTomorrow(d.start!))
        XCTAssertEqual(d.dateConfidence, .confident)
    }

    func testLunchTomorrowIsNoonAsAGuess() {
        let d = parse("lunch tomorrow")
        XCTAssertEqual(d.title, "Lunch")
        XCTAssertFalse(d.isAllDay)
        XCTAssertEqual(cal.component(.hour, from: d.start!), 12)
        XCTAssertTrue(cal.isDateInTomorrow(d.start!))
        XCTAssertEqual(d.dateConfidence, .guess)
    }

    func testMealWithExplicitTimeIsConfident() {
        let d = parse("lunch tomorrow 1pm")
        XCTAssertEqual(cal.component(.hour, from: d.start!), 13)
        XCTAssertEqual(d.dateConfidence, .confident)
    }
}
