import CoreGraphics
import Foundation
import SpeedateCases
import SpeedateCore

// Renders every capture case as a stand-in screenshot, reads it with real text recognition (fast and accurate),
// and checks the result against tests/capture-cases.txt. Also runs your own screenshots in tests/private-fixtures/
// (each picture plus a same-named .txt with "now:" and the expected lines) when that folder exists.
// Stand-in pictures are saved to evidence/standins/ so you can look at them.

let root = CaptureCases.defaultFile.deletingLastPathComponent().deletingLastPathComponent()
let evidence = root.appendingPathComponent("evidence/standins")
let extractor = CaptureExtractor()

func ms(_ seconds: Double) -> String { "\(Int((seconds * 1000).rounded())) ms" }
func median(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.sorted()[xs.count / 2] }

struct Run { var results: [CaptureCases.Result]; var readTimes: [Double]; var totalTimes: [Double] }

func run(_ items: [(CaptureCases.Case, CGImage)], level: TextReader.Level) -> Run {
    var results: [CaptureCases.Result] = []
    var reads: [Double] = []
    var totals: [Double] = []
    for (c, image) in items {
        let t0 = CFAbsoluteTimeGetCurrent()
        let lines = (try? TextReader.read(image, level: level)) ?? []
        let t1 = CFAbsoluteTimeGetCurrent()
        let result = extractor.extract(lines, now: c.now, calendar: CaseTable.calendar)
        let t2 = CFAbsoluteTimeGetCurrent()
        reads.append(t1 - t0)
        totals.append(t2 - t0)
        results.append(CaptureCases.check(c, result))
    }
    return Run(results: results, readTimes: reads, totalTimes: totals)
}

// FIRSTREAD=1 FILE=<screenshot> [IDLE=<s>] [DRAG=<s>]: in a fresh process, warm up as the app does at launch, wait IDLE
// seconds, then (with DRAG) warm up again in the background as ⇧⌘E does and wait DRAG seconds (the drag), then time the
// first and a second read of the screenshot. scripts/first-read.sh runs it on the private screenshots.
if ProcessInfo.processInfo.environment["FIRSTREAD"] != nil, let file = ProcessInfo.processInfo.environment["FILE"] {
    let env = ProcessInfo.processInfo.environment
    TextReader.warmUp()
    if let idle = Double(env["IDLE"] ?? "") { Thread.sleep(forTimeInterval: idle) }
    if let drag = Double(env["DRAG"] ?? "") {
        Thread.detachNewThread { TextReader.warmUp() }
        Thread.sleep(forTimeInterval: drag)
    }
    func timedRead() -> Int {
        let start = CFAbsoluteTimeGetCurrent()
        guard let image = TextReader.load(URL(fileURLWithPath: file)) else { fatalError("can't load \(file)") }
        _ = extractor.extract((try? TextReader.read(image)) ?? [])
        return Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded())
    }
    let first = timedRead(), second = timedRead()
    print("\(first) \(second)")
    exit(0)
}

do {
    TextReader.warmUp()
    var failed = false

    // Stand-ins
    let cases = try CaptureCases.load()
    let items = cases.map { c -> (CaptureCases.Case, CGImage) in
        let image = StandIn.render(c)
        let name = c.name.prefix(40).replacingOccurrences(of: "[^A-Za-z0-9]+", with: "-", options: .regularExpression)
        StandIn.save(image, to: evidence.appendingPathComponent("\(name).png"))
        // Through a file, exactly like a real capture: written, loaded, deleted, then read.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("speedate-standin-\(UUID().uuidString).png")
        StandIn.save(image, to: file)
        guard let captured = TextReader.loadAndRemove(file) else { fatalError("couldn't load \(file.path)") }
        return (c, captured)
    }
    // DUMP=<part of a case name>: print the lines the reader returns, then stop.
    if let want = ProcessInfo.processInfo.environment["DUMP"] {
        for (c, image) in items where c.name.lowercased().contains(want.lowercased()) {
            print("== \(c.name)")
            for l in (try? TextReader.read(image)) ?? [] {
                print(String(format: "  y %6.1f  h %5.1f  x %6.1f  w %6.1f  %@", l.y, l.height, l.x, l.width, l.text))
            }
        }
    }
    let dumping = ProcessInfo.processInfo.environment["DUMP"] != nil
    var passing: [TextReader.Level] = []
    for level in dumping ? [] : [TextReader.Level.fast, .accurate] {
        let r = run(items, level: level)
        let ok = r.results.allSatisfy(\.passed)
        if ok { passing.append(level) }
        print(CaptureCases.report(r.results, heading: "Stand-in screenshots, \(level.rawValue) text recognition"))
        print("Timing (\(level.rawValue)): reading text median \(ms(median(r.readTimes))), slowest \(ms(r.readTimes.max() ?? 0)); "
              + "reading + finding events median \(ms(median(r.totalTimes))), slowest \(ms(r.totalTimes.max() ?? 0))")
        print("")
        if level == TextReader.defaultLevel && !ok { failed = true }
    }
    if !dumping { print("The app uses: \(TextReader.defaultLevel.rawValue). Levels that read every stand-in correctly: "
          + (passing.isEmpty ? "none" : passing.map(\.rawValue).joined(separator: ", "))) }

    // Your screenshots (never committed)
    let privateDir = root.appendingPathComponent("tests/private-fixtures")
    if let files = try? FileManager.default.contentsOfDirectory(at: privateDir, includingPropertiesForKeys: nil) {
        var privateItems: [(CaptureCases.Case, CGImage)] = []
        for image in files where ["png", "jpg", "jpeg", "heic"].contains(image.pathExtension.lowercased()) {
            let sidecar = image.deletingPathExtension().appendingPathExtension("txt")
            guard let text = try? String(contentsOf: sidecar, encoding: .utf8) else {
                print("  (skipped \(image.lastPathComponent): no \(sidecar.lastPathComponent) with what's expected)")
                continue
            }
            // The .txt holds "now: …" (when the screenshot was taken), then "expect:" and the expected lines.
            guard let c = try CaptureCases.parse("=== \(image.lastPathComponent)\n" + text).first, !c.expect.isEmpty,
                  let cg = TextReader.load(image) else {
                print("  (skipped \(image.lastPathComponent): its .txt needs “expect:” followed by what should be found)")
                continue
            }
            if let want = ProcessInfo.processInfo.environment["DUMP"] {  // DUMP=<part of the file name>
                if image.lastPathComponent.lowercased().contains(want.lowercased()) {
                    print("== \(image.lastPathComponent)")
                    for l in (try? TextReader.read(cg)) ?? [] {
                        print(String(format: "  y %6.1f  h %5.1f  x %6.1f  w %6.1f  %@", l.y, l.height, l.x, l.width, l.text))
                    }
                }
                continue
            }
            privateItems.append((c, cg))
        }
        if dumping { exit(0) }
        print("")
        if privateItems.isEmpty {
            print("Your screenshots (tests/private-fixtures): none yet")
        } else {
            let r = run(privateItems, level: TextReader.defaultLevel)
            print(CaptureCases.report(r.results, heading: "Your screenshots (tests/private-fixtures)"))
            print("Timing: median \(ms(median(r.totalTimes))), slowest \(ms(r.totalTimes.max() ?? 0))")
            failed = failed || r.results.contains { !$0.passed }
        }
    }
    exit(failed ? 1 : 0)
} catch {
    FileHandle.standardError.write("capturecheck: \(error.localizedDescription)\n".data(using: .utf8)!)
    exit(2)
}
