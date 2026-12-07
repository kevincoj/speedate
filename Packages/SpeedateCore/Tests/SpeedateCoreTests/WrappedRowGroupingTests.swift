import XCTest
@testable import SpeedateCore

final class WrappedRowGroupingTests: XCTestCase {
    func testOverlappingCellsUniteAllMatchingRowsRegardlessOfInputOrder() {
        let lines = [
            OCRLine(text: "Cedar Annex", x: 500, y: 100, width: 120, height: 18),
            OCRLine(text: "4pm-5pm", x: 300, y: 109.5, width: 100, height: 22),
            OCRLine(text: "3.0", x: 700, y: 109.6, width: 30, height: 19),
            OCRLine(text: "Lec 3", x: 20, y: 110, width: 60, height: 16),
            OCRLine(text: "MW", x: 200, y: 110, width: 30, height: 18),
            OCRLine(text: "320B", x: 500, y: 121, width: 50, height: 19),
        ]
        for offset in lines.indices {
            let reordered = Array(lines[offset...]) + Array(lines[..<offset])
            let rows = CaptureExtractor.rows(from: reordered)
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.cells.map(\.text), ["Lec 3", "MW", "4pm-5pm", "Cedar Annex 320B", "3.0"])
        }
    }

    func testDetachedWrappedCellJoinsOnlyTheRowItStraddles() {
        let rows = CaptureExtractor.rows(from: [
            OCRLine(text: "Lec 3", x: 20, y: 70, width: 60, height: 16),
            OCRLine(text: "3pm-4pm", x: 300, y: 70, width: 100, height: 16),
            OCRLine(text: "Cedar Annex", x: 500, y: 100, width: 120, height: 16),
            OCRLine(text: "Dis 3A", x: 20, y: 110, width: 60, height: 16),
            OCRLine(text: "4pm-5pm", x: 300, y: 110, width: 100, height: 16),
            OCRLine(text: "320B", x: 500, y: 120, width: 50, height: 16),
            OCRLine(text: "Lab 3B", x: 20, y: 140, width: 60, height: 16),
            OCRLine(text: "5pm-6pm", x: 300, y: 140, width: 100, height: 16),
        ])
        XCTAssertEqual(rows.map { $0.cells.map(\.text) }, [
            ["Lec 3", "3pm-4pm"],
            ["Dis 3A", "4pm-5pm", "Cedar Annex 320B"],
            ["Lab 3B", "5pm-6pm"],
        ])
    }

    func testFirstColumnLinesStaySeparateFromChatMetadata() {
        let rows = CaptureExtractor.rows(from: [
            OCRLine(text: "Avery", x: 20, y: 100, width: 50, height: 16),
            OCRLine(text: "9:41 PM", x: 300, y: 110, width: 60, height: 16),
            OCRLine(text: "Read", x: 400, y: 110, width: 40, height: 16),
            OCRLine(text: "Dinner tomorrow?", x: 20, y: 120, width: 160, height: 16),
        ])
        XCTAssertEqual(rows.map { $0.cells.map(\.text) }, [
            ["Avery"], ["9:41 PM", "Read"], ["Dinner tomorrow?"],
        ])
    }
}
