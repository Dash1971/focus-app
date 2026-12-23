import XCTest
#if canImport(LockInCore)
@testable import LockInCore
#else
@testable import LockIn
#endif

final class FlappyPolicyTests: XCTestCase {
    func testDifficultyRisesGraduallyAndCapsAtFiftyForever() {
        let start = FlappyDifficulty(activeSeconds: 0)
        XCTAssertEqual(start.level, 1)
        XCTAssertEqual(start.speed, 132)
        for seconds in 1...980 {
            let before = FlappyDifficulty(activeSeconds: Double(seconds - 1))
            let after = FlappyDifficulty(activeSeconds: Double(seconds))
            XCTAssertGreaterThanOrEqual(after.speed, before.speed)
            XCTAssertLessThan(after.speed - before.speed, 0.11)
            XCTAssertLessThanOrEqual(after.gapHeight, before.gapHeight)
            XCTAssertLessThanOrEqual(after.spawnInterval, before.spawnInterval)
            XCTAssertLessThanOrEqual(after.level, 50)
        }
        let cap = FlappyDifficulty(activeSeconds: 980)
        let later = FlappyDifficulty(activeSeconds: 100_000)
        XCTAssertEqual(cap.level, 50)
        XCTAssertEqual(cap.speed, later.speed)
        XCTAssertEqual(cap.gapHeight, later.gapHeight)
        XCTAssertEqual(cap.spawnInterval, later.spawnInterval)
        XCTAssertGreaterThan(later.spawnInterval, 0)
    }
    func testNoSuddenSpeedJumpWhenLevelChanges() {
        let before = FlappyDifficulty(activeSeconds: 19.999)
        let after = FlappyDifficulty(activeSeconds: 20.001)
        XCTAssertEqual(before.level, 1)
        XCTAssertEqual(after.level, 2)
        XCTAssertEqual(before.speed, after.speed, accuracy: 0.001)
    }

    private func arm(_ y: Double, x: Double = 0.35, elbowOffset: Double = 0) -> PushUpPose.Arm? {
        PushUpPose.Arm(shoulder: CGPoint(x: x, y: y),
                       elbow: CGPoint(x: x + elbowOffset, y: (y + 0.2) / 2),
                       wrist: CGPoint(x: x, y: 0.2), aspect: 9.0 / 16.0)
    }

    func testFrontFacingPoseWorksWithBothArmsOrOneOccluded() throws {
        let left = arm(0.7)
        let right = arm(0.7, x: 0.65)
        let both = try XCTUnwrap(PushUpPose(left: left, right: right))
        XCTAssertEqual(both.shoulder.x, 0.5, accuracy: 0.00001)
        XCTAssertEqual(both.height, 0.5, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(PushUpPose(left: left, right: nil)).height, both.height, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(PushUpPose(left: nil, right: right)).height, both.height, accuracy: 0.00001)
        XCTAssertNil(PushUpPose(left: nil, right: nil))
    }

    func testMissingInvalidAndUprightLimbsCannotStartTracking() {
        let shoulder = CGPoint(x: 0.4, y: 0.7)
        let elbow = CGPoint(x: 0.4, y: 0.5)
        let wrist = CGPoint(x: 0.4, y: 0.3)
        XCTAssertNil(PushUpPose.Arm(shoulder: shoulder, elbow: nil, wrist: wrist, aspect: 1))
        XCTAssertNil(PushUpPose.Arm(shoulder: shoulder, elbow: elbow, wrist: nil, aspect: 1))
        XCTAssertNil(PushUpPose.Arm(shoulder: wrist, elbow: elbow, wrist: shoulder, aspect: 1))
        XCTAssertNil(PushUpPose.Arm(shoulder: shoulder, elbow: elbow, wrist: wrist, hip: wrist, aspect: 1))
        XCTAssertNil(arm(.nan))
        XCTAssertNil(arm(1.1))
    }

    func testShouldersDriveBirdDownAndUpWithPlantedWrists() throws {
        var filter = PushUpTrackingFilter()
        let top = PushUpPose(left: arm(0.7), right: nil)
        let bottom = PushUpPose(left: arm(0.36, elbowOffset: -0.3), right: nil)
        let high = try XCTUnwrap(filter.update(top, at: 0))
        XCTAssertLessThan(high, 0.24)
        var previous = high
        for frame in 1...15 {
            let current = try XCTUnwrap(filter.update(bottom, at: Double(frame) / 30))
            XCTAssertGreaterThanOrEqual(current, previous)
            XCTAssertLessThanOrEqual(current - previous, 2.4 / 30 + 0.00001)
            previous = current
        }
        XCTAssertGreaterThan(previous, 0.76)
        for frame in 16...30 {
            let current = try XCTUnwrap(filter.update(top, at: Double(frame) / 30))
            XCTAssertLessThanOrEqual(current, previous)
            previous = current
        }
        XCTAssertEqual(previous, high, accuracy: 0.01)
    }

    func testBriefLossHoldsThenPausesAndReacquiresAtNewScale() throws {
        var filter = PushUpTrackingFilter()
        let pose = PushUpPose(left: arm(0.7), right: nil)
        let high = try XCTUnwrap(filter.update(pose, at: 1))
        XCTAssertEqual(filter.update(nil, at: 1.1), high)
        XCTAssertEqual(filter.update(nil, at: 1.2), high)
        XCTAssertNil(filter.update(nil, at: 1.25))
        XCTAssertNil(filter.update(pose, at: 1.1))
        let nearer = PushUpPose(left: arm(0.9), right: nil)
        XCTAssertEqual(try XCTUnwrap(filter.update(nearer, at: 1.3)), high, accuracy: 0.00001)
    }

    func testSmoothingRejectsJitterAndIsIndependentOfFrameRate() throws {
        var thirty = PushUpTrackingFilter()
        let high = thirty.update(PushUpPose(left: arm(0.7), right: nil), at: 0)
        XCTAssertEqual(thirty.update(PushUpPose(left: arm(0.699), right: nil), at: 0.1), high)
        var sixty = thirty
        let lower = PushUpPose(left: arm(0.65), right: nil)
        for frame in 1...3 { _ = thirty.update(lower, at: 0.1 + Double(frame) / 30) }
        for frame in 1...6 { _ = sixty.update(lower, at: 0.1 + Double(frame) / 60) }
        XCTAssertEqual(try XCTUnwrap(thirty.level), try XCTUnwrap(sixty.level), accuracy: 0.000001)
    }

    func testHandsFreeStartAndDeliberateRestart() {
        var start = PushUpStart()
        XCTAssertFalse(start.observe(level: 0.2, at: 0, restarting: false))
        XCTAssertFalse(start.observe(level: 0.21, at: 0.1, restarting: false))
        XCTAssertTrue(start.observe(level: 0.31, at: 0.2, restarting: false))
        start = PushUpStart()
        XCTAssertFalse(start.observe(level: 0.3, at: 1, restarting: true))
        XCTAssertFalse(start.observe(level: 0.7, at: 1.2, restarting: true))
        XCTAssertFalse(start.observe(level: 0.71, at: 2.1, restarting: true))
        XCTAssertTrue(start.ready)
        XCTAssertTrue(start.observe(level: 0.58, at: 2.2, restarting: true))
    }

    func testReferenceMatchesAspectFillPreviewCropping() {
        XCTAssertEqual(FlappyPreview.previewCoordinate(0.25, imageWidth: 720, imageHeight: 1280, viewWidth: 400, viewHeight: 400, horizontal: true), 100, accuracy: 0.000001)
        XCTAssertEqual(FlappyPreview.previewCoordinate(0.25, imageWidth: 720, imageHeight: 1280, viewWidth: 400, viewHeight: 400, horizontal: false), 22.222222, accuracy: 0.000001)
        XCTAssertEqual(FlappyPreview.previewCoordinate(0.5, imageWidth: 720, imageHeight: 1280, viewWidth: 320, viewHeight: 568, horizontal: false), 284, accuracy: 0.000001)
    }

}
