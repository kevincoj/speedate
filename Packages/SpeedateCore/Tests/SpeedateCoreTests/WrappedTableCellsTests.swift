import XCTest
import SpeedateCases

final class WrappedTableCellsTests: XCTestCase {
    func testWrappedCellStraddlesCentredCellsAtWebLineSpacing() throws {
        let lines = CaptureCases.layout([
            "Lec 1 | MW | 5pm-6:50pm | Pine Science / 4100B | 5.0 | Lin, R.",
            "Dis 1B | F | 10am-10:50am | Cedar Hall 215 | 0.0 | Vale, T.",
        ], wrapCells: true)
        let first = try XCTUnwrap(lines.first { $0.text == "Pine Science" })
        let second = try XCTUnwrap(lines.first { $0.text == "4100B" })
        let time = try XCTUnwrap(lines.first { $0.text == "5pm-6:50pm" })
        XCTAssertEqual(first.x, second.x)
        XCTAssertEqual(second.y - first.y, first.height * 1.25, accuracy: 0.001)
        XCTAssertLessThan(first.y, time.y)
        XCTAssertGreaterThan(second.y + second.height, time.y + time.height)
        XCTAssertEqual(time.y + time.height / 2, (first.y + second.y + second.height) / 2, accuracy: 0.001)
        let nextRow = try XCTUnwrap(lines.first { $0.text == "Dis 1B" })
        XCTAssertEqual(nextRow.y, second.y + second.height + 4, accuracy: 0.001)
        for text in ["Lec 1", "MW", "5.0", "Lin, R."] {
            XCTAssertEqual(try XCTUnwrap(lines.first { $0.text == text }).y, time.y)
        }
    }

    func testSlashIsLiteralUnlessWrappingIsEnabledInsideATable() {
        let table = "Lec 1 | Pine Science / 4100B"
        XCTAssertEqual(CaptureCases.layout([table]).map(\.text), ["Lec 1", "Pine Science / 4100B"])
        XCTAssertEqual(CaptureCases.layout(["Pine Science / 4100B"], wrapCells: true).map(\.text), ["Pine Science / 4100B"])
    }

    func testStudyListControlWithSingleLineRoomsPasses() throws {
        var control = try XCTUnwrap(CaptureCases.load().first { $0.name == "Study list: wrapped Location cells stay with their centred row" })
        XCTAssertTrue(control.wrapCells)
        control.wrapCells = false
        control.text = control.text.map { $0.replacingOccurrences(of: " / ", with: " ") }
        let result = try XCTUnwrap(CaptureCases.run([control]).first)
        XCTAssertTrue(result.passed, result.mismatches.joined(separator: "; ") + " · " + result.got.joined(separator: " / "))
    }
}
