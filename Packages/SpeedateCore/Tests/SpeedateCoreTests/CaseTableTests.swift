import XCTest
import SpeedateCases

/// Every strict row in tests/parser-cases.txt must pass (fixed "now": Mon Nov 30, 2026, 9:00 PM).
final class CaseTableTests: XCTestCase {
    func testStrictCasesPass() throws {
        let results = CaseTable.run(try CaseTable.load())
        XCTAssertGreaterThan(results.count, 20)
        for r in results where r.testCase.strict && !r.passed {
            XCTFail("line \(r.testCase.line) “\(r.testCase.phrase)”: expected \(r.expected) · got \(r.got)")
        }
    }

    func testOpenCasesDoNotCrash() throws {
        _ = CaseTable.run(try CaseTable.load().filter { !$0.strict })
    }
}

/// Every case in tests/capture-cases.txt must pass (text laid out like a screenshot, no image).
final class CaptureCaseTests: XCTestCase {
    func testCaptureCasesPass() throws {
        let results = CaptureCases.run(try CaptureCases.load())
        XCTAssertGreaterThan(results.count, 15)
        for r in results where !r.passed {
            XCTFail("\(r.testCase.name) (line \(r.testCase.line)): \(r.mismatches.joined(separator: "; ")) · got \(r.got.joined(separator: " / "))")
        }
    }
}
