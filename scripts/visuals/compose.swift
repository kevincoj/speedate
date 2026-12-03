import AppKit
import CoreText

// compose <frames dir> <fonts dir> <out dir>
// Builds the Speedate visuals from real recorded frames (cropped and scaled only; nothing redrawn):
// hero-1280x800.png, social-1280x640.png, steps-syllabus.png, steps-quickadd.png.
let args = CommandLine.arguments
let framesDir = URL(fileURLWithPath: args[1]), fontsDir = URL(fileURLWithPath: args[2]), outDir = URL(fileURLWithPath: args[3])
for f in ["newsreader.ttf", "sans.ttf", "sans-regular.ttf"] {
    CTFontManagerRegisterFontsForURL(fontsDir.appendingPathComponent(f) as CFURL, .process, nil)
}
let ink = NSColor(srgbRed: 0x17 / 255, green: 0x17 / 255, blue: 0x15 / 255, alpha: 1)
let muted = NSColor(srgbRed: 0x5b / 255, green: 0x5b / 255, blue: 0x54 / 255, alpha: 1)
let yellow = NSColor(srgbRed: 0xf5 / 255, green: 0xdc / 255, blue: 0x77 / 255, alpha: 1)
let rule = NSColor(srgbRed: 0xd9 / 255, green: 0xd7 / 255, blue: 0xcf / 255, alpha: 1)
func serif(_ s: CGFloat) -> NSFont { NSFont(name: "Newsreader-Bold", size: s)! }
func sans(_ s: CGFloat, bold: Bool = false) -> NSFont { NSFont(name: bold ? "DMSans-SemiBold" : "DMSans-Regular", size: s)! }

func load(_ name: String) -> NSImage {
    guard let i = NSImage(contentsOf: framesDir.appendingPathComponent(name)) else { fatalError("missing \(name)") }
    return i
}

/// Draws into a W×H pixel canvas with a top-left origin.
func canvas(_ w: Int, _ h: Int, _ out: String, _ draw: () -> Void) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: w, height: h)
    NSGraphicsContext.saveGraphicsState()
    let cg = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    cg.translateBy(x: 0, y: CGFloat(h))
    cg.scaleBy(x: 1, y: -1)
    let ctx = NSGraphicsContext(cgContext: cg, flipped: true)
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: w, height: h).fill()
    draw()
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: outDir.appendingPathComponent(out))
    print("wrote \(out) \(w)×\(h)")
}

/// Part of a frame (`from`, top-left origin in frame pixels) into `to`, with an optional rounded clip and hairline.
func crop(_ img: NSImage, _ from: NSRect, _ to: NSRect, radius: CGFloat = 0, border: Bool = true) {
    let src = NSRect(x: from.minX, y: img.size.height - from.maxY, width: from.width, height: from.height)  // image space is bottom-left
    NSGraphicsContext.saveGraphicsState()
    let path = NSBezierPath(roundedRect: to, xRadius: radius, yRadius: radius)
    path.addClip()
    img.draw(in: to, from: src, operation: .copy, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
    NSGraphicsContext.restoreGraphicsState()
    if border {
        rule.setStroke()
        let b = NSBezierPath(roundedRect: to.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        b.lineWidth = 1
        b.stroke()
    }
}

func text(_ s: String, _ font: NSFont, _ color: NSColor, at p: NSPoint, kern: CGFloat = 0, width: CGFloat? = nil, align: NSTextAlignment = .left) {
    let para = NSMutableParagraphStyle()
    para.alignment = align
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .kern: kern, .paragraphStyle: para]
    let str = NSAttributedString(string: s, attributes: attrs)
    if let width {
        str.draw(with: NSRect(x: p.x, y: p.y, width: width, height: 400), options: [.usesLineFragmentOrigin])
    } else {
        str.draw(at: p)
    }
}

func arrow(center c: NSPoint, size: CGFloat) {
    yellow.setFill()
    NSBezierPath(ovalIn: NSRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size)).fill()
    ink.setStroke()
    let p = NSBezierPath()
    p.lineWidth = size * 0.07
    p.lineCapStyle = .round
    p.lineJoinStyle = .round
    p.move(to: NSPoint(x: c.x - size * 0.22, y: c.y))
    p.line(to: NSPoint(x: c.x + size * 0.2, y: c.y))
    p.move(to: NSPoint(x: c.x + size * 0.05, y: c.y - size * 0.15))
    p.line(to: NSPoint(x: c.x + size * 0.21, y: c.y))
    p.line(to: NSPoint(x: c.x + size * 0.05, y: c.y + size * 0.15))
    p.stroke()
}

// MARK: Hero (before → after)

let syllabus = load("syllabus.png")
let oct = load("scene1-6-october.png"), nov = load("scene1-7-november.png"), dec = load("scene1-8-december.png")
// Each calendar strip: the day numbers and the event line, three days wide.
let strips: [(String, NSImage, NSRect)] = [
    ("October 2026", oct, NSRect(x: 686, y: 512, width: 507, height: 62)),
    ("November 2026", nov, NSRect(x: 686, y: 374, width: 507, height: 62)),
    ("December 2026", dec, NSRect(x: 686, y: 100, width: 507, height: 62)),
    ("", dec, NSRect(x: 10, y: 236, width: 507, height: 62)),  // same month: no second label
]
let tableCrop = NSRect(x: 160, y: 150, width: 775, height: 200)

func hero(_ w: Int, _ h: Int, _ name: String, titled: Bool = true) {
    canvas(w, h, name) {
        let m: CGFloat = 60
        let compact = h < 700
        if titled {
            text("Speedate", serif(compact ? 60 : 68), ink, at: NSPoint(x: m, y: compact ? 36 : 52), kern: -1.4)
            text("Drag over a syllabus. The dates land in your calendar.", sans(compact ? 24 : 26), muted,
                 at: NSPoint(x: m, y: compact ? 112 : 138))
        }
        let stripW: CGFloat = titled ? (compact ? 480 : 540) : 560
        let gap: CGFloat = compact ? 10 : 18
        func labelH(_ l: String) -> CGFloat { l.isEmpty ? 8 - gap : 24 }
        let column = strips.reduce(CGFloat(0)) { $0 + labelH($1.0) + stripW * $1.2.height / $1.2.width + gap } - gap
        // Untitled: the two columns sit in the middle of the image.
        let top: CGFloat = titled ? (compact ? 186 : 236) : (CGFloat(h) - column - 34) / 2
        // Left: the syllabus table, level with the middle of the calendar column.
        let leftW: CGFloat = titled ? 540 : 490
        let tableH = leftW * tableCrop.height / tableCrop.width
        let tableY = top + 34 + (column - tableH) / 2
        text("SYLLABUS", sans(14, bold: true), muted, at: NSPoint(x: m, y: tableY - 30), kern: 1.6)
        crop(syllabus, tableCrop, NSRect(x: m, y: tableY, width: leftW, height: tableH), radius: 8)
        // Right: Google Calendar strips.
        let rightX = CGFloat(w) - m - stripW
        text("GOOGLE CALENDAR", sans(14, bold: true), muted, at: NSPoint(x: rightX, y: top), kern: 1.6)
        var y = top + 34
        for (label, img, r) in strips {
            if !label.isEmpty { text(label, sans(15, bold: true), ink, at: NSPoint(x: rightX, y: y)) }
            y += labelH(label)
            let sh = stripW * r.height / r.width
            crop(img, r, NSRect(x: rightX, y: y, width: stripW, height: sh), radius: 6)
            y += sh + gap
        }
        arrow(center: NSPoint(x: (m + leftW + rightX) / 2, y: tableY + tableH / 2), size: 58)
    }
}
hero(1280, 800, "hero-1280x800.png")
hero(1280, 640, "social-1280x640.png")
hero(1280, 800, "card-1280x800.png", titled: false)

// MARK: Step-by-step panels

// phone: one panel per row and bigger captions, for narrow screens (the portfolio swaps it in under 700 px).
func steps(_ title: String, _ panels: [(String, String)], _ name: String, phone: Bool = false) {
    let cols = phone ? 1 : 2
    let w = phone ? 760 : 1320, m: CGFloat = phone ? 20 : 40, gap: CGFloat = 40
    let pw = (CGFloat(w) - 2 * m - gap * CGFloat(cols - 1)) / CGFloat(cols), ph = pw * 800 / 1280
    let capH: CGFloat = phone ? 92 : 74, badgeD: CGFloat = phone ? 50 : 38, capSize: CGFloat = phone ? 32 : 22
    let top: CGFloat = phone ? 100 : 110
    let rows = (panels.count + cols - 1) / cols
    let h = Int(top + CGFloat(rows) * (ph + capH) + CGFloat(rows - 1) * gap / 2 + m / 2)
    canvas(w, h, name) {
        text(title, serif(phone ? 50 : 46), ink, at: NSPoint(x: m, y: phone ? 22 : 30), kern: -0.8)
        for (i, (file, caption)) in panels.enumerated() {
            let col = CGFloat(i % cols), row = CGFloat(i / cols)
            let x = m + col * (pw + gap), y = top + row * (ph + capH + gap / 2)
            crop(load(file), NSRect(x: 0, y: 0, width: 1280, height: 800), NSRect(x: x, y: y, width: pw, height: ph), radius: 10)
            let badge = NSRect(x: x, y: y + ph + 16, width: badgeD, height: badgeD)
            yellow.setFill()
            NSBezierPath(ovalIn: badge).fill()
            text("\(i + 1)", sans(phone ? 26 : 20, bold: true), ink, at: NSPoint(x: badge.minX, y: badge.minY + (phone ? 9 : 7)), width: badgeD, align: .center)
            text(caption, sans(capSize), ink, at: NSPoint(x: x + badgeD + 14, y: y + ph + (phone ? 22 : 21)))
        }
    }
}
let syllabusSteps = [
    ("drag.png", "Press ⇧⌘E and drag over the dates"),
    ("scene1-3-checklist.png", "Check the list: every row is editable"),
    ("scene1-5-bubble.png", "Press Enter: 4 events added"),
    ("scene1-8-december.png", "They're in your Google Calendar"),
]
let quickAddSteps = [
    ("scene2-2-d.png", "Press ⇧⌘D in any app"),
    ("scene2-3-typed.png", "Type it like a text: “dinner with sam tmr 7”"),
    ("scene2-5-bubble.png", "Press Enter: added for Wed Oct 7, 7 PM"),
    ("scene2-6-oct.png", "It's in your Google Calendar"),
]
steps("Syllabus → calendar", syllabusSteps, "steps-syllabus.png")
steps("Quick-add from anywhere", quickAddSteps, "steps-quickadd.png")
steps("Syllabus → calendar", syllabusSteps, "steps-syllabus-phone.png", phone: true)
steps("Quick-add from anywhere", quickAddSteps, "steps-quickadd-phone.png", phone: true)
