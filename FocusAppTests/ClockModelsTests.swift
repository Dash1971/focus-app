import XCTest
#if canImport(LockInCore)
@testable import LockInCore
#else
import AVFoundation
import UserNotifications
@testable import LockIn
#endif

final class ClockModelsTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private var midnight: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 31))!
    }

    func testMidnightNoonAndZoneChange() {
        var clock = ClockPreferences()
        clock.twentyFourHour = false
        XCTAssertEqual(clock.reading(at: midnight, calendar: calendar).spokenTime, "12:00:00 AM")
        XCTAssertEqual(clock.reading(at: midnight.addingTimeInterval(43200), calendar: calendar).spokenTime, "12:00:00 PM")
        clock.twentyFourHour = true
        XCTAssertEqual(clock.reading(at: midnight.addingTimeInterval(-1), calendar: calendar).spokenTime, "23:59:59")
        XCTAssertEqual(clock.reading(at: midnight, calendar: calendar).spokenTime, "00:00:00")
        clock.seconds = false
        var local = calendar
        local.timeZone = TimeZone(secondsFromGMT: 20700)!
        XCTAssertEqual(clock.reading(at: midnight, calendar: local).spokenTime, "05:45")
    }

    func testDateFormatsAndHiddenSubsets() {
        var date = ClockDate()
        date.visible.insert(.year)
        XCTAssertEqual(date.text(at: midnight, calendar: calendar), "Thursday, December 31, 2026")
        date.visible = [.month, .day]
        XCTAssertEqual(date.text(at: midnight, calendar: calendar), "December 31")
        date.visible = [.weekday]
        XCTAssertEqual(date.text(at: midnight, calendar: calendar), "Thursday")
        date.format = .short
        XCTAssertEqual(date.text(at: midnight, calendar: calendar), "Thu")
        date.format = .numeric
        date.order = [.day, .month, .year, .weekday]
        date.visible = [.day, .month, .year]
        XCTAssertEqual(date.text(at: midnight, calendar: calendar), "31/12/2026")
        XCTAssertEqual(date.text(at: midnight.addingTimeInterval(86400), calendar: calendar), "01/01/2027")
        for mask in 0..<16 {
            date.visible = Set(date.order.enumerated().compactMap { mask & (1 << $0.offset) == 0 ? nil : $0.element })
            let text = date.text(at: midnight, calendar: calendar)
            XCTAssertEqual(text.isEmpty, mask == 0)
            XCTAssertEqual(text, text.trimmingCharacters(in: CharacterSet(charactersIn: " /,")))
        }
    }

    func testBareTimeAndSavedPreferences() throws {
        var clock = ClockPreferences()
        clock.date.visible = []
        clock.twentyFourHour = true
        clock.seconds = false
        clock.chime = ClockChime(enabled: true, halfHour: true, volume: 0.25, tone: .double)
        clock.spacing = 0.12
        clock.ink = ClockColor(1, 0.5, 0.25)
        for style in ClockPreferences.Style.allCases {
            clock.style = style
            XCTAssertEqual(clock.reading(at: midnight, calendar: calendar), ClockReading(groups: ["00", "00"], period: nil, date: ""))
            XCTAssertEqual(try JSONDecoder().decode(ClockPreferences.self, from: JSONEncoder().encode(clock)), clock)
        }
    }

    func testChimeOnlyAtBoundariesWithoutDuplicatesOrCatchUp() {
        var gate = ClockChimeGate()
        var chime = ClockChime(enabled: true)
        func plays(_ offset: Double, visible: Bool = true) -> Bool {
            gate.shouldPlay(at: midnight.addingTimeInterval(offset), chime: chime, visible: visible, calendar: calendar)
        }
        XCTAssertFalse(plays(-1))
        XCTAssertTrue(plays(0))
        XCTAssertFalse(plays(0.1))
        XCTAssertFalse(plays(1))
        XCTAssertFalse(plays(1799))
        XCTAssertFalse(plays(1800))
        chime.halfHour = true
        XCTAssertFalse(plays(3600)) // long suspension
        XCTAssertFalse(plays(5399))
        XCTAssertTrue(plays(5400))
        XCTAssertFalse(plays(7199))
        XCTAssertFalse(plays(7200, visible: false))
        chime.outsideClock = true
        XCTAssertFalse(plays(8999))
        XCTAssertTrue(plays(9000, visible: false))
        XCTAssertFalse(plays(10799))
        XCTAssertTrue(plays(10801)) // one second late following a brief stall
        XCTAssertFalse(plays(10802))
    }

    func testBackgroundScheduleRequiresExplicitOptIn() {
        var chime = ClockChime()
        XCTAssertTrue(chime.minutes.isEmpty)
        chime.enabled = true
        XCTAssertTrue(chime.backgroundMinutes.isEmpty)
        chime.outsideClock = true
        XCTAssertEqual(chime.backgroundMinutes, [0])
        chime.halfHour = true
        XCTAssertEqual(chime.backgroundMinutes, [0, 30])
        chime.volume = 0
        XCTAssertTrue(chime.backgroundMinutes.isEmpty)
        chime.volume = 1
        chime.enabled = false
        XCTAssertTrue(chime.backgroundMinutes.isEmpty)
    }

    #if !canImport(LockInCore)
    @MainActor
    func testPreferencesSurviveControllerRecreation() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = ClockController(defaults: defaults)
        controller.preferences.typeface = .serif
        controller.preferences.style = .flip
        controller.preferences.date.visible = [.year]
        XCTAssertEqual(controller.preferences, ClockController(defaults: defaults).preferences)
    }

    func testActualAudioAndCalendarTriggers() throws {
        var unique = Set<Data>()
        for tone in ClockChime.Tone.allCases {
            var peaks = [Float]()
            for volume in [0.25, 1.0] {
                let url = try ClockSound.file(for: ClockChime(volume: volume, tone: tone))
                let file = try AVAudioFile(forReading: url)
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
                try file.read(into: buffer)
                let samples = try XCTUnwrap(buffer.floatChannelData?[0])
                let wave = UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength))
                peaks.append(try XCTUnwrap(wave.max()))
                XCTAssertTrue(unique.insert(try Data(contentsOf: url)).inserted)
                XCTAssertLessThan(Double(file.length) / file.processingFormat.sampleRate, 0.5)
                for minute in [0, 30] {
                    let request = ClockSound.request(minute: minute, file: url)
                    let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
                    XCTAssertTrue(trigger.repeats)
                    XCTAssertEqual(trigger.dateComponents.minute, minute)
                    XCTAssertNil(trigger.dateComponents.hour)
                    XCTAssertEqual(trigger.dateComponents.second, 0)
                    let next = try XCTUnwrap(trigger.nextTriggerDate())
                    XCTAssertEqual(Calendar.current.component(.minute, from: next), minute)
                    XCTAssertEqual(Calendar.current.component(.second, from: next), 0)
                    XCTAssertNotNil(request.content.sound)
                    XCTAssertTrue(request.identifier.hasPrefix(ClockSound.prefix))
                }
            }
            XCTAssertGreaterThan(peaks[1], 0.5)
            XCTAssertEqual(peaks[0] / peaks[1], 0.25, accuracy: 0.01)
        }
    }
    #endif
}
