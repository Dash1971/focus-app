import Foundation

struct ClockPreferences: Equatable, Codable {
    enum Style: String, Codable, CaseIterable {
        case digital = "Standard Digital", flip = "Flip Clock", minimal = "Minimal"
    }
    enum Typeface: String, Codable, CaseIterable {
        case system = "System", rounded = "Rounded", mono = "Mono", serif = "Serif"
    }
    enum Layout: String, Codable, CaseIterable {
        case horizontal = "Single row", stacked = "Stacked", adaptive = "Auto"
    }

    var style: Style = .digital
    var typeface: Typeface = .rounded
    var layout: Layout = .adaptive
    var twentyFourHour = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") == false
    var seconds = true
    var scale = 0.94
    var spacing = 0.04
    var ink = ClockColor(0.96, 0.97, 1)
    var background = ClockColor(0.035, 0.04, 0.055)
    var date = ClockDate()
    var chime = ClockChime()

    func reading(at instant: Date, calendar: Calendar = .autoupdatingCurrent) -> ClockReading {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: instant)
        let hour = parts.hour ?? 0
        let displayHour = twentyFourHour ? hour : (hour + 11) % 12 + 1
        var groups = [displayHour, parts.minute ?? 0]
        if seconds { groups.append(parts.second ?? 0) }
        return ClockReading(
            groups: groups.map { String(format: "%02d", $0) },
            period: twentyFourHour ? nil : (hour < 12 ? "AM" : "PM"),
            date: date.text(at: instant, calendar: calendar)
        )
    }
}

struct ClockReading: Equatable {
    let groups: [String]
    let period: String?
    let date: String

    var spokenTime: String {
        groups.joined(separator: ":") + (period.map { " " + $0 } ?? "")
    }
}

struct ClockColor: Equatable, Codable {
    var red, green, blue: Double

    init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

struct ClockDate: Equatable, Codable {
    enum Field: String, Codable, CaseIterable {
        case weekday = "Day of the week", month = "Month", day = "Date", year = "Year"
    }
    enum Format: String, Codable, CaseIterable {
        case long = "Full names", short = "Abbreviated", numeric = "Numeric"
    }
    var order = Field.allCases
    var visible: Set<Field> = [.weekday, .month, .day]
    var format: Format = .long

    func text(at instant: Date, calendar: Calendar) -> String {
        let fields = order.filter(visible.contains)
        guard !fields.isEmpty else { return "" }
        let parts = calendar.dateComponents([.weekday, .month, .day, .year], from: instant)
        var result = ""
        var previous: Field?
        for field in fields {
            if let previous {
                if field == .weekday || previous == .weekday {
                    result += ", "
                } else if format == .numeric {
                    result += "/"
                } else {
                    result += previous == .day && field == .year ? ", " : " "
                }
            }

            switch field {
            case .weekday:
                let names = format == .short ? calendar.shortWeekdaySymbols : calendar.weekdaySymbols
                result += names[(parts.weekday ?? 1) - 1]
            case .month:
                let month = parts.month ?? 1
                let names = format == .short ? calendar.shortMonthSymbols : calendar.monthSymbols
                result += format == .numeric || !names.indices.contains(month - 1)
                    ? String(format: "%02d", month) : names[month - 1]
            case .day:
                result += String(format: format == .numeric ? "%02d" : "%d", parts.day ?? 1)
            case .year:
                result += String(parts.year ?? 0)
            }
            previous = field
        }
        return result
    }
}

struct ClockChime: Equatable, Codable {
    enum Tone: String, Codable, CaseIterable {
        case soft = "Soft", bright = "Bright", double = "Double"
    }

    var enabled = false
    var halfHour = false
    var outsideClock = false
    var volume = 0.5
    var tone: Tone = .soft

    var minutes: [Int] {
        guard enabled, volume > 0 else { return [] }
        return halfHour ? [0, 30] : [0]
    }

    var backgroundMinutes: [Int] { outsideClock ? minutes : [] }
}

// Compare actual wall-clock seconds, never count timer ticks or replay missed hours on resume.
struct ClockChimeGate {
    private var lastSecond: Int?

    mutating func shouldPlay(at date: Date, chime: ClockChime, visible: Bool,
                             calendar: Calendar = .autoupdatingCurrent) -> Bool {
        let second = Int(date.timeIntervalSince1970.rounded(.down))
        guard second != lastSecond else { return false }
        let previous = lastSecond
        lastSecond = second
        guard let previous, (1...3).contains(second - previous),
              visible || chime.outsideClock, !chime.minutes.isEmpty else { return false }
        let parts = calendar.dateComponents([.minute, .second], from: date)
        // A short main-thread stall may skip :00. Ring only if this tick crossed it.
        guard let elapsed = parts.second, elapsed < second - previous else { return false }
        return chime.minutes.contains(parts.minute ?? -1)
    }
}
