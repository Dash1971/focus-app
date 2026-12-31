import AVFoundation
import SwiftUI
import UserNotifications

@MainActor
final class ClockController: ObservableObject {
    @Published var preferences: ClockPreferences {
        didSet {
            guard preferences != oldValue else { return }
            defaults.set(try? JSONEncoder().encode(preferences), forKey: Self.key)
            if preferences.chime != oldValue.chime {
                chimeError = nil
                if !preferences.chime.backgroundMinutes.isEmpty || !oldValue.chime.backgroundMinutes.isEmpty {
                    updateNotifications(requestPermission: true)
                }
            }
        }
    }
    @Published private(set) var chimeError: String?
    private static let key = "clock.preferences.v1"
    private let defaults: UserDefaults
    private var gate = ClockChimeGate()
    private var player: AVAudioPlayer?
    private var scheduling: Task<Void, Never>?
    private var visibleFaces = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferences = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(ClockPreferences.self, from: $0) } ?? ClockPreferences()
    }

    func faceAppeared() { visibleFaces += 1 }
    func faceDisappeared() { visibleFaces = max(0, visibleFaces - 1) }

    func tick(at date: Date, alarmActive: Bool) {
        guard gate.shouldPlay(at: date, chime: preferences.chime, visible: visibleFaces > 0),
              !alarmActive, UIApplication.shared.applicationState == .active else { return }
        play()
    }

    func play() {
        do {
            let url = try ClockSound.file(for: preferences.chime)
            try AVAudioSession.sharedInstance().setCategory(.ambient)
            player = try AVAudioPlayer(contentsOf: url)
            guard player?.play() == true else {
                chimeError = "Couldn’t play the chime. Check your audio output."
                return
            }
        } catch {
            chimeError = error.localizedDescription
        }
    }

    func refresh() {
        gate = ClockChimeGate()
        if !preferences.chime.backgroundMinutes.isEmpty {
            updateNotifications(requestPermission: false)
        }
    }

    // Serialize changes so a late permission response or add cannot restore a disabled chime.
    private func updateNotifications(requestPermission: Bool) {
        let chime = preferences.chime
        chimeError = nil
        let previous = scheduling
        previous?.cancel()
        scheduling = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            let minutes = chime.backgroundMinutes
            let unused = [0, 30].filter { !minutes.contains($0) }.map(ClockSound.identifier)
            if !unused.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: unused)
                center.removeDeliveredNotifications(withIdentifiers: unused)
            }
            guard !minutes.isEmpty else { return }
            do {
                var settings = await center.notificationSettings()
                if settings.authorizationStatus == .notDetermined && requestPermission && !Task.isCancelled {
                    _ = try await center.requestAuthorization(options: [.alert, .sound])
                    settings = await center.notificationSettings()
                }
                try Task.checkCancellation()
                guard settings.authorizationStatus == .authorized, settings.soundSetting == .enabled else {
                    self?.chimeError = "Enable notifications and sounds for LockIn in Settings to hear background chimes."
                    return
                }
                let file = try ClockSound.file(for: chime)
                for minute in minutes {
                    try Task.checkCancellation()
                    try await center.add(ClockSound.request(minute: minute, file: file))
                }
            } catch {
                if !Task.isCancelled {
                    self?.chimeError = "Couldn’t schedule the chime. \(error.localizedDescription)"
                }
            }
        }
    }
}

enum ClockSound {
    static let prefix = "clock.chime."
    static func identifier(_ minute: Int) -> String { prefix + String(minute) }

    static func request(minute: Int, file: URL) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = minute == 0 ? "Hourly chime" : "Half-hour chime"
        content.sound = UNNotificationSound(named: UNNotificationSoundName(file.lastPathComponent))
        content.threadIdentifier = "clock.chimes"
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: DateComponents(minute: minute, second: 0), repeats: true
        )
        return UNNotificationRequest(identifier: identifier(minute), content: content, trigger: trigger)
    }

    // Normal notifications have no per-request gain. Render the selected level into
    // a short PCM sound shared with the foreground preview. iOS controls final volume.
    static func file(for chime: ClockChime) throws -> URL {
        let library = try FileManager.default.url(for: .libraryDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let folder = library.appendingPathComponent("Sounds", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let level = Int((min(1, max(0, chime.volume)) * 20).rounded())
        let url = folder.appendingPathComponent("LockIn-\(chime.tone.rawValue)-\(level).wav")
        if !FileManager.default.fileExists(atPath: url.path) {
            let temporary = folder.appendingPathComponent("\(UUID()).wav")
            defer { try? FileManager.default.removeItem(at: temporary) }
            try render(chime.tone, gain: Double(level) / 20, to: temporary)
            try FileManager.default.moveItem(at: temporary, to: url)
        }
        return url
    }

    private static func render(_ tone: ClockChime.Tone, gain: Double, to url: URL) throws {
        let rate = 22050.0
        let duration = tone == .double ? 0.16 : 0.36
        let count = AVAudioFrameCount(rate * (tone == .double ? 0.36 : duration))
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let samples = buffer.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
        buffer.frameLength = count
        let frequency = tone == .soft ? 523.25 : (tone == .bright ? 1046.5 : 784)
        for frame in 0..<Int(count) {
            let time = Double(frame) / rate
            let t = tone == .double ? time.truncatingRemainder(dividingBy: 0.2) : time
            let envelope = min(1, t / 0.008) * pow(max(0, 1 - t / duration), 2)
            samples[frame] = Float(0.8 * gain * envelope * sin(2 * .pi * frequency * t))
        }
        let output = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ])
        try output.write(from: buffer)
    }
}
