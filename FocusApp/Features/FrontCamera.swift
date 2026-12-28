import AVFoundation
import CoreImage
import SwiftUI
import UIKit
import Vision

final class FrontCameraController: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Mode { case pushUp, facePresence }
    struct FaceSample { let visible: Bool; let uptime: TimeInterval }
    struct PushUpSample: Equatable {
        let eyeLine: CGPoint
        let imageSize: CGSize
        let uptime: TimeInterval
    }
    private let mode: Mode
    @Published private(set) var faceSample: FaceSample?

    init(mode: Mode) { self.mode = mode; super.init() }

    enum Status: Equatable {
        case requestingPermission, starting, lookingForFace, lookingForHead, tracking, denied, unavailable, failed
    }
    @Published private(set) var status: Status = .starting
    @Published private(set) var pushUpSample: PushUpSample?
    let session = AVCaptureSession()

    // Configuration, frame processing and shutdown share one serial queue.
    private let cameraQueue = DispatchQueue(label: "com.dash1971.focusapp.front-camera")
    private let intentLock = NSLock()
    private var runID: UUID?
    private var configured = false
    private lazy var detector = HeadDetector()
    private var filter = HeadTrackingFilter()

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
            self.filter = HeadTrackingFilter()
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
            self.filter = HeadTrackingFilter()
            if !self.session.isRunning { self.session.startRunning() }
            if self.mode == .pushUp {
                self.publish(nil, status: self.session.isRunning ? .lookingForHead : .failed, id: id)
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
                let remaining = HeadTrackingFilter.grace - (ProcessInfo.processInfo.systemUptime - sample.uptime)
                guard remaining > 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in
                    guard let self, self.isCurrent(id), self.pushUpSample?.uptime == sample.uptime else { return }
                    self.pushUpSample = nil
                    self.status = .lookingForHead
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
        let head = detector.detect(in: handler, buffer: buffer)
        guard let level = filter.update(head, at: now) else {
            publish(nil, status: .lookingForHead, id: id)
            return
        }
        // Held frames must not extend the stream's expiry.
        guard let head else { return }
        publish(PushUpSample(eyeLine: CGPoint(x: head.x, y: level), imageSize: size, uptime: now),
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

// Game only. No pose, gaze or head-angle gate on a close front-facing player.
final class HeadDetector {
    private let faces = VNDetectFaceLandmarksRequest()
    private let poses = VNDetectHumanBodyPoseRequest()

    func detect(in handler: VNImageRequestHandler, buffer: CVPixelBuffer) -> CGPoint? {
        if let point = eyeLine(in: handler) { return point }

        // Very close heads can fill too much of the pose model's input.
        // Only retry on a miss. The live preview still uses the original frame.
        let image = CIImage(cvPixelBuffer: buffer)
        let bounds = image.extent.insetBy(dx: -image.extent.width / 2, dy: -image.extent.height / 2)
        let padded = image.composited(over: CIImage(color: .black).cropped(to: bounds))
        guard let point = eyeLine(in: VNImageRequestHandler(ciImage: padded, orientation: .up)) else { return nil }
        return HeadTrackingFilter.unpad(point)
    }

    private func eyeLine(in handler: VNImageRequestHandler) -> CGPoint? {
        if (try? handler.perform([faces])) != nil,
           let face = faces.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) {
            let box = face.boundingBox
            let eyes = [face.landmarks?.leftEye, face.landmarks?.rightEye].compactMap { $0 }
            let points = eyes.flatMap { $0.normalizedPoints }
            // Fall back to the upper half of the face if the eyes are obscured.
            let y = points.isEmpty ? 0.6 : points.map(\.y).reduce(0, +) / CGFloat(points.count)
            return CGPoint(x: box.midX, y: box.minY + y * box.height)
        }

        // When looking down, a face box may disappear. Vision's head joints
        // can still follow the player without visible arms or a full body.
        guard (try? handler.perform([poses])) != nil else { return nil }
        for pose in poses.results ?? [] {
            func joint(_ name: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
                guard let point = try? pose.recognizedPoint(name), point.confidence >= 0.3 else { return nil }
                return point.location
            }
            let eyes = [joint(.leftEye), joint(.rightEye)].compactMap { $0 }
            if !eyes.isEmpty {
                return CGPoint(x: eyes.map(\.x).reduce(0, +) / CGFloat(eyes.count),
                               y: eyes.map(\.y).reduce(0, +) / CGFloat(eyes.count))
            }
            if let nose = joint(.nose) { return nose }
        }
        return nil
    }
}
