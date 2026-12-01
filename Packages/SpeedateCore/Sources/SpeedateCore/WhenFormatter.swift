import Foundation

/// Shows a date/time as text the user can read and edit, and that `QuickAddParser.parseWhen` reads back.
/// Examples: "Thu Dec 3, 3:00–4:00 PM" · "Fri Dec 4, all day" · "Due Thu Dec 4, 11:59 PM".
public enum WhenFormatter {
    public static func string(for when: When?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let when else { return "" }
        let day = dayString(when.start, now: now, calendar: calendar)

        if when.isAllDay {
            return when.isDeadline ? "Due \(day)" : "\(day), all day"
        }
        if when.isDeadline {
            return "Due \(day), \(time(when.end, calendar: calendar))"
        }
        if !calendar.isDate(when.start, inSameDayAs: when.end), when.end.timeIntervalSince(when.start) < 24 * 3600 {
            // Overnight ("9:00 PM–1:00 AM"): reads back as ending the next day.
            return "\(day), \(time(when.start, calendar: calendar))–\(time(when.end, calendar: calendar))"
        }
        if !calendar.isDate(when.start, inSameDayAs: when.end) {
            return "\(day), \(time(when.start, calendar: calendar)) – \(dayString(when.end, now: now, calendar: calendar)), \(time(when.end, calendar: calendar))"
        }
        let sameHalf = calendar.component(.hour, from: when.start) / 12 == calendar.component(.hour, from: when.end) / 12
        let startText = sameHalf ? time(when.start, calendar: calendar, withPeriod: false) : time(when.start, calendar: calendar)
        return "\(day), \(startText)–\(time(when.end, calendar: calendar))"
    }

    private static func formatter(_ format: String, calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = format
        return f
    }

    private static func dayString(_ date: Date, now: Date, calendar: Calendar) -> String {
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return formatter(sameYear ? "EEE MMM d" : "EEE MMM d, yyyy", calendar: calendar).string(from: date)
    }

    private static func time(_ date: Date, calendar: Calendar, withPeriod: Bool = true) -> String {
        formatter(withPeriod ? "h:mm a" : "h:mm", calendar: calendar).string(from: date)
    }
}
