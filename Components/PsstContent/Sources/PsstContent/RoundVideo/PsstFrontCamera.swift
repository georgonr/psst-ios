// PSST (L2c): front camera + microphone capture for round videos (iOS only; the simulator has no camera and
// gets the placeholder of PsstRoundVideoRecorderView). Uses the existing NSCameraUsageDescription /
// NSMicrophoneUsageDescription texts of the app.
#if os(iOS)
import AVFoundation
import SwiftUI
import UIKit

@MainActor
public final class PsstFrontCamera: NSObject, PsstRoundVideoCamera {
    private let session = AVCaptureSession()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let sessionQueue = DispatchQueue(label: "psst.round-video.session")
    private var completion: (@MainActor (Result<URL, Error>) -> Void)?
    private var isConfigured = false

    /// nil on devices without a front camera (and on the simulator).
    public static func makeIfAvailable() -> PsstFrontCamera? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) == nil ? nil : PsstFrontCamera()
    }

    public var previewView: AnyView {
        AnyView(PsstCameraPreview(session: session))
    }

    public func start() async throws {
        guard await Self.requestAccess(.video) else { throw PsstRoundVideoRecorderError.permissionDenied }
        let hasMicrophone = await Self.requestAccess(.audio) // video without sound when the microphone is denied
        if !isConfigured {
            try configure(withAudio: hasMicrophone)
            isConfigured = true
        }
        let session = session
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async {
                if !session.isRunning { session.startRunning() }
                continuation.resume()
            }
        }
    }

    public func stop() {
        if movieOutput.isRecording { movieOutput.stopRecording() }
        let session = session
        sessionQueue.async { if session.isRunning { session.stopRunning() } }
    }

    public func startRecording(to url: URL, maxDuration: TimeInterval, completion: @escaping @MainActor (Result<URL, Error>) -> Void) {
        guard session.isRunning, !movieOutput.isRecording else {
            completion(.failure(PsstRoundVideoRecorderError.recordingFailed))
            return
        }
        self.completion = completion
        movieOutput.maxRecordedDuration = CMTime(seconds: maxDuration, preferredTimescale: 600)
        if let connection = movieOutput.connection(with: .video) {
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true // the file looks like the selfie preview
            }
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 } // portrait
        }
        try? FileManager.default.removeItem(at: url)
        movieOutput.startRecording(to: url, recordingDelegate: self)
    }

    public func stopRecording() {
        if movieOutput.isRecording { movieOutput.stopRecording() }
    }

    private func configure(withAudio: Bool) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .high
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let cameraInput = try? AVCaptureDeviceInput(device: camera), session.canAddInput(cameraInput) else {
            throw PsstRoundVideoRecorderError.cameraUnavailable
        }
        session.addInput(cameraInput)
        if withAudio, let microphone = AVCaptureDevice.default(for: .audio),
           let microphoneInput = try? AVCaptureDeviceInput(device: microphone), session.canAddInput(microphoneInput) {
            session.addInput(microphoneInput)
        }
        guard session.canAddOutput(movieOutput) else { throw PsstRoundVideoRecorderError.cameraUnavailable }
        session.addOutput(movieOutput)
    }

    private static func requestAccess(_ type: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: type)
        default: return false
        }
    }
}

extension PsstFrontCamera: AVCaptureFileOutputRecordingDelegate {
    public nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                                       from connections: [AVCaptureConnection], error: Error?) {
        // Reaching maxRecordedDuration reports an "error" whose userInfo says the file finished successfully.
        let finishedOK = error == nil || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        Task { @MainActor in
            let completion = self.completion
            self.completion = nil
            completion?(finishedOK ? .success(outputFileURL) : .failure(error ?? PsstRoundVideoRecorderError.recordingFailed))
        }
    }
}

private struct PsstCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer } // swiftlint:disable:this force_cast
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) { }
}
#endif
