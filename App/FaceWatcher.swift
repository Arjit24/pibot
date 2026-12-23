import AVFoundation
import UIKit

/// Tells the page where a face is, so the character's eyes can follow it.
/// It only gets the position from iOS. No picture is kept or sent anywhere.
final class FaceWatcher: NSObject, AVCaptureMetadataOutputObjectsDelegate {
    var onFace: ((_ x: Double, _ y: Double, _ isSeen: Bool) -> Void)?
    /// Called when it stops by itself, with the reason.
    var onStop: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let output = AVCaptureMetadataOutput()
    private let work = DispatchQueue(label: "pibot.face")
    private var preview: AVCaptureVideoPreviewLayer?
    private var lost: Timer?
    private(set) var isOn = false

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(warmth), name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
    }

    func start(done: @escaping Answer) {
        guard !isOn else { return done(.success([:])) }
        guard !Self.isHot else { return done(.failure(Say("The phone is too warm for that right now."))) }
        CameraViewController.ask { [weak self] ok in
            guard let self = self else { return }
            guard ok else { return done(.failure(Say("I can't use the camera. Allow it on the phone: Settings > Pibot > Camera."))) }
            self.isOn = true
            self.work.async {
                let works = self.setUp()
                if works { self.session.startRunning() }
                onMain {
                    if works { return done(.success([:])) }
                    self.isOn = false
                    done(.failure(Say("The front camera isn't working.")))
                }
            }
        }
    }

    private func setUp() -> Bool {
        if !session.inputs.isEmpty { return true }
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input), session.canAddOutput(output)
        else { return false }
        session.beginConfiguration()
        if session.canSetSessionPreset(.cif352x288) { session.sessionPreset = .cif352x288 }
        session.addInput(input)
        session.addOutput(output)
        guard output.availableMetadataObjectTypes.contains(.face) else {
            session.removeInput(input)
            session.removeOutput(output)
            session.commitConfiguration()
            return false
        }
        output.metadataObjectTypes = [.face]
        output.setMetadataObjectsDelegate(self, queue: .main)
        session.commitConfiguration()
        // Few pictures a second keep the phone cool.
        let slowest = camera.activeFormat.videoSupportedFrameRateRanges.map { $0.minFrameRate }.min() ?? 15
        if (try? camera.lockForConfiguration()) != nil {
            let rate = CMTime(value: 1, timescale: CMTimeScale(max(6, slowest.rounded(.up))))
            camera.activeVideoMinFrameDuration = rate
            camera.activeVideoMaxFrameDuration = rate
            camera.unlockForConfiguration()
        }
        // Never shown. It only turns the camera's directions into the screen's.
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        layer.videoGravity = .resize
        layer.connection?.videoOrientation = .portrait
        preview = layer
        return true
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard isOn else { return }
        let faces = objects.compactMap { preview?.transformedMetadataObject(for: $0)?.bounds }
        guard let face = faces.max(by: { $0.width < $1.width }) else { return }
        onFace?(Double(face.midX - 50) / 50, Double(face.midY - 50) / 50, true)
        lost?.invalidate()
        lost = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in self?.onFace?(0, 0, false) }
    }

    func stop() {
        guard isOn else { return }
        isOn = false
        lost?.invalidate()
        work.async { [session] in session.stopRunning() }
    }

    private static var isHot: Bool {
        let state = ProcessInfo.processInfo.thermalState
        return state == .serious || state == .critical
    }

    @objc private func warmth() {
        onMain { [weak self] in
            guard let self = self, self.isOn, Self.isHot else { return }
            self.stop()
            self.onStop?("I stopped watching, because the phone is getting warm.")
        }
    }
}
