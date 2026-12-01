import Foundation
import SpeedateCases

// Prints the phrase table (tests/parser-cases.txt) as expected vs. got. Exits 1 if a strict case fails.
let file = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) } ?? CaseTable.defaultFile
do {
    let results = CaseTable.run(try CaseTable.load(file))
    print(CaseTable.report(results))
    exit(results.contains { $0.testCase.strict && !$0.passed } ? 1 : 0)
} catch {
    FileHandle.standardError.write("Couldn't read \(file.path): \(error.localizedDescription)\n".data(using: .utf8)!)
    exit(2)
}
