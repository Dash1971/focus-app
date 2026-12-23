import AVFoundation
import SwiftUI
import UIKit
import Vision

final class FrontCameraController: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Mode { case pushUp, facePresence }
    struct FaceSample { let visible: Bool; let uptime: TimeInterval }
    struct PushUpSample: Equatable {
        let shoulder: CGPoint
        let imageSize: CGSize
        let level: Double
        let uptime: TimeInterval
    }
    private let mode: Mode
    @Published private(set) var faceSample: FaceSample?

    init(mode: Mode) { self.mode = mode; super.init() }

    enum Status: Equatable {
        case requestingPermission, starting, lookingForFace, lookingForPose, tracking, denied, unavailable, failed
    }
    @Published private(set) var status: Status = .starting
    @Published private(set) var pushUpSample: PushUpSample?
    let session = AVCaptureSession()

    // Configuration, frame processing and shutdown share one serial queue.
    private let cameraQueue = DispatchQueue(label: "com.dash1971.focusapp.front-camera")
    private let intentLock = NSLock()
    private var runID: UUID?
    private var configured = false
    private lazy var detector = PushUpDetector()
    private var filter = PushUpTrackingFilter()

    func start() {
        intentLock.lock()
        guard runID == nil else { intentLock.unlock(); return }
        let id = UUID()
        runID = id
        intentLock.unlock()
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configureAndStart(id)
        case .notDetermined:
            status = .requestingPermission
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, self.isCurrent(id) else { return }
                    if granted { self.configureAndStart(id) }
                    else { self.status = .denied }
                }
            }
        case .denied, .restricted: status = .denied
        @unknown default: status = .failed
        }
    }

    func stop() {
        intentLock.lock(); runID = nil; intentLock.unlock()
        pushUpSample = nil
        faceSample = nil
        cameraQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning { self.session.stopRunning() }
            self.filter = PushUpTrackingFilter()
        }
    }

    private func isCurrent(_ id: UUID) -> Bool {
        intentLock.lock(); defer { intentLock.unlock() }
        return runID == id
    }

    private func configureAndStart(_ id: UUID) {
        status = .starting
        cameraQueue.async { [weak self] in
            guard let self, self.isCurrent(id) else { return }
            if !self.configured, !self.configureSession(id) { return }
            guard self.isCurrent(id) else { return }
            self.filter = PushUpTrackingFilter()
            if !self.session.isRunning { self.session.startRunning() }
            if self.mode == .pushUp {
                self.publish(nil, status: self.session.isRunning ? .lookingForPose : .failed, id: id)
            } else {
                self.publish(nil, status: .lookingForFace, id: id)
            }
        }
    }

    private func configureSession(_ id: UUID) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // A failed attempt must not leave a partial input/output on retry.
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) else {
            publish(nil, status: .unavailable, id: id); return false
        }
        do {
            let input = try AVCaptureDeviceInput(device: camera)
            guard session.canAddInput(input) else { publish(nil, status: .failed, id: id); return false }
            session.addInput(input)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: cameraQueue)
            guard session.canAddOutput(output) else { publish(nil, status: .failed, id: id); return false }
            session.addOutput(output)
            // Rotate/mirror the pixel buffer and preview identically. Vision
            // then receives upright pixels, avoiding the old orientation guess.
            if let connection = output.connection(with: .video) {
                configurePortrait(connection)
            } else if mode == .pushUp {
                publish(nil, status: .failed, id: id)
                return false
            }
            try camera.lockForConfiguration()
            if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
            if camera.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { camera.whiteBalanceMode = .continuousAutoWhiteBalance }
            camera.unlockForConfiguration()
            configured = true
            return true
        } catch { publish(nil, status: .failed, id: id); return false }
    }

    private func publish(_ sample: PushUpSample?, status: Status, id: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrent(id) else { return }
            if let sample {
                // A stopped stream sends no "lost" frame. Expire its last
                // sample even if capture or Vision stops calling us entirely.
                let remaining = PushUpTrackingFilter.grace - (ProcessInfo.processInfo.systemUptime - sample.uptime)
                guard remaining > 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in
                    guard let self, self.isCurrent(id), self.pushUpSample?.uptime == sample.uptime else { return }
                    self.pushUpSample = nil
                    self.status = .lookingForPose
                }
            }
            self.pushUpSample = sample
            if self.status != status { self.status = status }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        intentLock.lock(); let id = runID; intentLock.unlock()
        guard let id else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Unlocking deliberately uses bounding boxes only: no eye landmarks,
        // pupil positions, gaze direction, identity recognition or recording.
        if mode == .facePresence {
            let request = VNDetectFaceRectanglesRequest()
            var visible = false
            do {
                try VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .up, options: [:]).perform([request])
                // Use presence, not capture quality or facial-feature confidence.
                // A mouth/chin change must not impose a facial-expression test.
                visible = request.results?.contains { $0.boundingBox.width > 0 && $0.boundingBox.height > 0 } == true
            } catch { visible = false }
            let detected = visible
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCurrent(id) else { return }
                self.faceSample = FaceSample(visible: detected, uptime: now)
                self.status = detected ? .tracking : .lookingForFace
            }
            return
        }
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .up, options: [:])
        let pose = try? detector.detect(in: handler, aspect: size.width / size.height)
        guard let level = filter.update(pose, at: now) else {
            publish(nil, status: .lookingForPose, id: id)
            return
        }
        // Missing joints never renew the last valid sample's expiry.
        guard let pose else { return }
        let shoulder = CGPoint(x: pose.shoulder.x, y: 1 - pose.shoulder.y)
        publish(PushUpSample(shoulder: shoulder, imageSize: size, level: level, uptime: now),
                status: .tracking, id: id)
    }
}

private func configurePortrait(_ connection: AVCaptureConnection) {
    connection.automaticallyAdjustsVideoMirroring = false
    if connection.isVideoMirroringSupported { connection.isVideoMirrored = true }
    if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
}

struct FrontCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ view: PreviewView, context: Context) { view.previewLayer.session = session }
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        override func layoutSubviews() {
            super.layoutSubviews()
            if let connection = previewLayer.connection { configurePortrait(connection) }
        }
    }
}

// Runs exclusively on the serial camera queue. Use a single observation's
// joints so the two arms can never come from different players.
final class PushUpDetector {
    private let request = VNDetectHumanBodyPoseRequest()

    func detect(in handler: VNImageRequestHandler, aspect: Double) throws -> PushUpPose? {
        try handler.perform([request])
        return request.results?.compactMap { observation -> PushUpPose? in
            func joint(_ name: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
                guard let point = try? observation.recognizedPoint(name), point.confidence >= 0.2 else { return nil }
                return point.location
            }
            let left = PushUpPose.Arm(shoulder: joint(.leftShoulder), elbow: joint(.leftElbow),
                                     wrist: joint(.leftWrist), hip: joint(.leftHip), aspect: aspect)
            let right = PushUpPose.Arm(shoulder: joint(.rightShoulder), elbow: joint(.rightElbow),
                                      wrist: joint(.rightWrist), hip: joint(.rightHip), aspect: aspect)
            return PushUpPose(left: left, right: right)
        }.max { $0.reach < $1.reach }
    }
}
