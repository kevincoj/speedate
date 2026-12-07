import XCTest
import SpeedateCore
import SpeedateCases

final class WrappedCellGeometryTests: XCTestCase {
    /// Fixed OCR geometry from the regression spec, with made-up text and no image recognition.
    /// Each tuple is (y, height, x, width, text), in points from the page's top left.
    func testWrappedLocationsStayWithTheirStudyListRows() throws {
        let geometry: [(Double, Double, Double, Double, String)] = [
            (40, 22, 44, 180, "Cloud Studies"),
            (70, 22, 44, 324, "71 - Patterns of Clouds"),
            (126, 18, 48, 302, "Grade Type: Mandatory Letter Grade"),
            (148, 18, 48, 434, "Final Exam: Tuesday March 16, 2027 6:30pm-9:30pm"),
            (172, 18, 150, 586, "Check back on 02/22/2027 (Monday of 8th week) for final exam location"),
            (209, 18, 509.8, 86.4, "Days Time"),
            (209.9, 16.2, 766, 64, "Location"),
            (210, 14, 356, 102, "Waitlist Status"),
            (210, 14, 988, 126, "Units Instructor"),
            (210, 16, 52, 198, "Change Section Status"),
            (240, 18, 770, 190, "Pine Science"),
            (249.3, 21.5, 555.9, 110.3, "5pm-6:50pm"),
            (249.5, 19, 993.9, 102.2, "5.0 Lin, R."),
            (250, 16, 78, 94, "• Lec 1"),
            (250, 16, 204, 68, "Enrolled"),
            (250, 18, 510, 34, "MW"),
            (250, 20, 356, 126, "Not Applicable"),
            (250, 22, 1236, 48, "2.9"),
            (261.4, 19.2, 769.8, 60.3, "4100B"),
            (298, 18, 76, 196, "• Lab 1A Enrolled"),
            (299.4, 15.2, 993.9, 74.2, "0.0 TA"),
            (300, 16, 520, 14, "F"),
            (300, 16, 560, 108, "10am-11:50am"),
            (300, 16, 770, 132, "Cedar Hall 215"),
            (300, 20, 356, 126, "Not Applicable"),

            (1040, 22, 44, 180, "Lantern Arts"),
            (1070, 22, 44, 300, "42 - Light and Form"),
            (1110, 18, 48, 434, "Final Exam: Friday March 19, 2027 11:30am-2:30pm"),
            (1134, 18, 150, 586, "Check back on 02/22/2027 (Monday of 8th week) for final exam location"),
            (1161.8, 20.4, 508, 88.1, "Days Time"),
            (1162, 18, 766, 66, "Location"),
            (1163.3, 13.5, 125.9, 56.3, "Section"),
            (1163.5, 12.9, 191.9, 56.2, "Status"),
            (1164, 14, 356, 102, "Waitlist Status"),
            (1164, 14, 988, 124, "Units Instructor"),
            (1164, 16, 52, 62, "Change"),
            (1196, 20, 766, 126, "Oak Hall A2"),
            (1197.5, 21, 1037.9, 102.2, "Moreno, T."),
            (1198, 14, 206, 66, "Enrolled"),
            (1198, 16, 126, 48, "Lec 2"),
            (1198, 16, 992, 32, "4.0"),
            (1198, 18, 356, 126, "Not Applicable"),
            (1198, 18, 504, 154, "MWF 2pm-2:50pm"),
            (1198, 20, 1238, 42, "4.8"),
            (1234, 20, 768, 194, "Harbor Life Sciences"),
            (1245.3, 17.4, 125.8, 58.4, "Dis 2A"),
            (1245.8, 14.4, 204, 68.1, "Enrolled"),
            (1246, 16, 522, 10, "T"),
            (1246, 16, 992, 28, "0.0"),
            (1246, 18, 356, 126, "Not Applicable"),
            (1246, 18, 1038, 30, "TA"),
            (1246, 20, 558, 122, "11am-11:50am"),
            (1256, 22, 770, 110, "Building 2210"),
        ]
        let lines = geometry.map {
            OCRLine(text: $0.4, x: $0.2, y: $0.0, width: $0.3, height: $0.1)
        }
        let expected = try XCTUnwrap(CaptureCases.parse("""
            === Study list with wrapped cells at fixed OCR coordinates
            now: Sun Dec 6 2026 11:53 PM
            expect:
            events: 6
            repeating: 4
            questions: none
            unknown:
            unticked:
            event 1: Cloud Studies 71 Final Exam | Tue Mar 16 2027 6:30 PM–9:30 PM | - | -
            event 2: Cloud Studies 71 Lec 1 | Mon Jan 4 2027 5:00 PM–6:50 PM | Pine Science 4100B | weekly Mon Wed until Wed Mar 10 2027 (guess)
            event 3: Cloud Studies 71 Lab 1A | Fri Jan 8 2027 10:00 AM–11:50 AM | Cedar Hall 215 | weekly Fri until Fri Mar 12 2027 (guess)
            event 4: Lantern Arts 42 Final Exam | Fri Mar 19 2027 11:30 AM–2:30 PM | - | -
            event 5: Lantern Arts 42 Lec 2 | Mon Jan 4 2027 2:00 PM–2:50 PM | Oak Hall A2 | weekly Mon Wed Fri until Fri Mar 12 2027 (guess)
            event 6: Lantern Arts 42 Dis 2A | Tue Jan 5 2027 11:00 AM–11:50 AM | Harbor Life Sciences Building 2210 | weekly Tue until Tue Mar 9 2027 (guess)
            """).first)
        let extracted = CaptureExtractor().extract(lines, now: expected.now, calendar: CaseTable.calendar)
        let result = CaptureCases.check(expected, extracted)
        XCTAssertTrue(result.passed, result.mismatches.joined(separator: "; ")
            + "\nActual rows:\n" + result.got.joined(separator: "\n"))
    }
}
