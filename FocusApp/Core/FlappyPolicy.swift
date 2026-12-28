import Foundation

struct FlappyDifficulty {
    let activeSeconds: TimeInterval
    private var progress: Double { min(49, max(0, activeSeconds) / 20) / 49 }
    var level: Int { 1 + Int(min(49, max(0, activeSeconds) / 20)) }
    var speed: Double { 132 + 98 * progress }
    var gapHeight: Double { 158 - 38 * progress }
    var spawnInterval: Double { 1.75 - 0.55 * progress }
}

enum FlappyPreview {
    // Match AVCaptureVideoPreviewLayer.resizeAspectFill, including cropping.
    static func previewCoordinate(_ value: Double, imageWidth: Double, imageHeight: Double,
                                  viewWidth: Double, viewHeight: Double, horizontal: Bool) -> Double {
        guard imageWidth > 0, imageHeight > 0, viewWidth > 0, viewHeight > 0 else { return 0 }
        let scale = max(viewWidth / imageWidth, viewHeight / imageHeight)
        let image = horizontal ? imageWidth : imageHeight
        let view = horizontal ? viewWidth : viewHeight
        return value * image * scale - (image * scale - view) / 2
    }
}

// Vision's origin is at the lower left. Keep an absolute eye-line, even
// when the player holds the bottom of a push-up for many seconds.
struct HeadTrackingFilter {
    static let grace: TimeInterval = 0.25
    private(set) var level: Double?
    private var lastValid: TimeInterval?
    private var lastFrame: TimeInterval?

    // The original image occupies the center half of each padded dimension.
    static func unpad(_ point: CGPoint) -> CGPoint? {
        guard (0.25...0.75).contains(point.x), (0.25...0.75).contains(point.y) else { return nil }
        return CGPoint(x: 2 * point.x - 0.5, y: 2 * point.y - 0.5)
    }

    mutating func update(_ head: CGPoint?, at time: TimeInterval) -> Double? {
        guard time.isFinite, time > (lastFrame ?? -.infinity) else { return level }
        lastFrame = time
        let elapsed = time - (lastValid ?? -.infinity)
        if elapsed > Self.grace { level = nil }
        guard let head, (0...1).contains(head.x), (0...1).contains(head.y) else { return level }
        let target = 1 - head.y
        if let previous = level {
            let change = target - previous
            let alpha = 1 - exp(-elapsed / 0.055)
            let limit = 2.4 * elapsed
            if abs(change) > 0.002 {
                level = previous + min(limit, max(-limit, change * alpha))
            }
        } else {
            level = target
        }
        lastValid = time
        return level
    }
}

// Only a new stroke starts a round. The initial pose can already be moving.
// After a collision, wait for a deliberate hold before accepting a restart.
struct PushUpStart {
    private var reference: Double?
    private var since: TimeInterval = 0
    private(set) var ready = false

    mutating func observe(level: Double, at time: TimeInterval, restarting: Bool) -> Bool {
        guard let reference else {
            self.reference = level
            since = time
            return false
        }
        let distance = abs(level - reference)
        if restarting && !ready && distance > 0.04 {
            self.reference = level
            since = time
        }
        ready = time - since >= (restarting ? 0.8 : 0.08)
        return ready && distance >= 0.07
    }
}
