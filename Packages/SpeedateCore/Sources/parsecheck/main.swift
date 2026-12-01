import Foundation
import SpeedateCases

// Prints the phrase table (tests/parser-cases.txt) and the capture table (tests/capture-cases.txt)
// as expected vs. got. Exits 1 if a strict phrase or any capture case fails.
var failed = false
do {
    let results = CaseTable.run(try CaseTable.load())
    print(CaseTable.report(results))
    failed = failed || results.contains { $0.testCase.strict && !$0.passed }

    print("")
    let captures = CaptureCases.run(try CaptureCases.load())
    print(CaptureCases.report(captures, heading: "Capture cases (text layout)"))
    failed = failed || captures.contains { !$0.passed }
} catch {
    FileHandle.standardError.write("Couldn't read the case tables: \(error.localizedDescription)\n".data(using: .utf8)!)
    exit(2)
}
exit(failed ? 1 : 0)
