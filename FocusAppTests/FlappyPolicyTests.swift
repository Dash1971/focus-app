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

    func testHeadStartsAtPreviewEyeHeightAndFollowsPushUpInBothDirections() throws {
        var filter = HeadTrackingFilter()
        let top = CGPoint(x: 0.5, y: 0.76)
        let bottom = CGPoint(x: 0.5, y: 0.22)
        let high = try XCTUnwrap(filter.update(top, at: 0))
        XCTAssertEqual(high, 0.24, accuracy: 0.00001)
        var previous = high
        for frame in 1...15 {
            let current = try XCTUnwrap(filter.update(bottom, at: Double(frame) / 30))
            XCTAssertGreaterThanOrEqual(current, previous)
            XCTAssertLessThanOrEqual(current - previous, 2.4 / 30 + 0.00001)
            previous = current
        }
        XCTAssertEqual(previous, 0.78, accuracy: 0.003)
        // Holding low must never auto-center the bird or require a new rep.
        for frame in 16...1815 {
            XCTAssertEqual(try XCTUnwrap(filter.update(bottom, at: Double(frame) / 30)), previous)
        }
        for frame in 1816...1830 {
            let current = try XCTUnwrap(filter.update(top, at: Double(frame) / 30))
            XCTAssertLessThanOrEqual(current, previous)
            previous = current
        }
        XCTAssertEqual(previous, high, accuracy: 0.003)
    }

    func testBriefLossHoldsThenPausesAndReacquiresWithoutOldCalibration() throws {
        var filter = HeadTrackingFilter()
        let head = CGPoint(x: 0.5, y: 0.75)
        let high = try XCTUnwrap(filter.update(head, at: 1))
        XCTAssertEqual(filter.update(nil, at: 1.1), high)
        XCTAssertEqual(filter.update(CGPoint(x: 0.5, y: CGFloat.nan), at: 1.2), high)
        XCTAssertNil(filter.update(nil, at: 1.3))
        XCTAssertNil(filter.update(head, at: 1.1))
        XCTAssertEqual(filter.update(CGPoint(x: 0.4, y: 0.25), at: 1.4), 0.75)
    }

    func testHorizontalMotionAndJitterDoNotSteerAndSmoothingIsTimeBased() throws {
        var thirty = HeadTrackingFilter()
        let high = thirty.update(CGPoint(x: 0.45, y: 0.7), at: 0)
        XCTAssertEqual(thirty.update(CGPoint(x: 0.85, y: 0.699), at: 0.1), high)
        var sixty = thirty
        let lower = CGPoint(x: 0.5, y: 0.65)
        for frame in 1...3 { _ = thirty.update(lower, at: 0.1 + Double(frame) / 30) }
        for frame in 1...6 { _ = sixty.update(lower, at: 0.1 + Double(frame) / 60) }
        XCTAssertEqual(try XCTUnwrap(thirty.level), try XCTUnwrap(sixty.level), accuracy: 0.000001)
    }

    func testCloseHeadFallbackUsesTheOriginalPreviewCoordinates() throws {
        let head = try XCTUnwrap(HeadTrackingFilter.unpad(CGPoint(x: 0.5, y: 0.65)))
        XCTAssertEqual(head.x, 0.5)
        XCTAssertEqual(head.y, 0.8, accuracy: 0.00001)
        XCTAssertNil(HeadTrackingFilter.unpad(CGPoint(x: 0.24, y: 0.5)))
        XCTAssertNil(HeadTrackingFilter.unpad(CGPoint(x: 0.5, y: 0.76)))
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
