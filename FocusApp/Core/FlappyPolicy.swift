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

// Vision locations have a bottom-left origin. Measure distances in units of
// image height so horizontal elbow motion has the right scale in portrait.
struct PushUpPose {
    struct Arm {
        let shoulder: CGPoint
        let wrist: CGPoint
        let reach: Double

        init?(shoulder: CGPoint?, elbow: CGPoint?, wrist: CGPoint?, hip: CGPoint? = nil, aspect: Double) {
            guard let shoulder, let elbow, let wrist, aspect.isFinite, aspect > 0,
                  [shoulder, elbow, wrist].allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) })
            else { return nil }
            func length(_ a: CGPoint, _ b: CGPoint) -> Double {
                hypot((a.x - b.x) * aspect, a.y - b.y)
            }
            let upper = length(shoulder, elbow)
            let lower = length(elbow, wrist)
            let reach = upper + lower
            // Allow bent arms and foreshortening at the bottom of a rep.
            // Reject tiny/degenerate limbs, raised hands and standing poses.
            guard min(upper, lower) > 0.015, reach > 0.09,
                  shoulder.y > wrist.y, elbow.y > wrist.y - 0.05 * reach,
                  hip.map({ $0.y > shoulder.y - 0.7 * reach }) ?? true else { return nil }
            self.shoulder = shoulder
            self.wrist = wrist
            self.reach = reach
        }
    }

    let shoulder: CGPoint
    let height: Double
    let reach: Double

    // Use both sides of one observation when possible. The nearer arm alone
    // can carry the signal when the other arm is occluded or out of frame.
    init?(left: Arm?, right: Arm?) {
        let arms = [left, right].compactMap { $0 }
        guard !arms.isEmpty else { return nil }
        let count = Double(arms.count)
        shoulder = CGPoint(x: arms.map(\.shoulder.x).reduce(0, +) / count,
                           y: arms.map(\.shoulder.y).reduce(0, +) / count)
        height = arms.reduce(0) { $0 + ($1.shoulder.y - $1.wrist.y) } / count
        reach = arms.map(\.reach).reduce(0, +) / count
    }
}

struct PushUpTrackingFilter {
    static let grace: TimeInterval = 0.22
    private(set) var level: Double?
    private var reach: Double?
    private var lastValid: TimeInterval?
    private var lastFrame: TimeInterval?

    mutating func update(_ pose: PushUpPose?, at time: TimeInterval) -> Double? {
        guard time.isFinite, time > (lastFrame ?? -.infinity) else { return level }
        lastFrame = time
        let elapsed = time - (lastValid ?? -.infinity)
        if elapsed > Self.grace { level = nil; reach = nil }
        guard let pose else { return level }
        // Use planted wrists as the floor. Keep the arm scale stable through
        // a bend, even when the upper arm points straight at the camera.
        let scale = reach ?? pose.reach
        reach = scale + max(0, pose.reach - scale) * 0.15
        // Map bent and extended arms across the playable pipe heights.
        // Screen Y increases downwards, opposite to Vision's vertical axis.
        let target = min(0.92, max(0.08, 1.16 - pose.height / scale))
        if let previous = level {
            let change = target - previous
            let alpha = 1 - exp(-elapsed / 0.065)
            let limit = 2.4 * elapsed
            if abs(change) > 0.006 {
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
