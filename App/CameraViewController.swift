import AVFoundation
import UIKit

/// Point at a letter, label or recipe, tap Read, and the words come back.
final class CameraViewController: UIViewController, AVCapturePhotoCaptureDelegate {
    /// The pages that were read, or nil when the person cancelled.
    var onDone: (([String]?) -> Void)?

    private let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let work = DispatchQueue(label: "pibot.camera")
    private var camera: AVCaptureDevice?
    private var preview: AVCaptureVideoPreviewLayer!
    private var pages: [String] = []
    private var isDone = false

    private let hint = UILabel()
    private let shutter = UIButton(configuration: .filled())
    private let cancel = UIButton(configuration: .gray())
    private let light = UIButton(configuration: .gray())
    private let more = UIButton(configuration: .gray())
    private let finish = UIButton(configuration: .filled())
    private var takesSeveral = false

    override var prefersStatusBarHidden: Bool { true }

    static func ask(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { ok in onMain { done(ok) } }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)

        hint.text = "Fill the screen with the words."
        hint.textColor = .white
        hint.font = .preferredFont(forTextStyle: .headline)
        hint.textAlignment = .center
        hint.numberOfLines = 0
        hint.layer.shadowOpacity = 0.8
        hint.layer.shadowRadius = 4
        hint.layer.shadowOffset = .zero

        style(shutter, "Read") { [weak self] in self?.take() }
        style(cancel, "Cancel") { [weak self] in self?.close(nil) }
        style(light, "Light") { [weak self] in self?.flipLight() }
        style(more, "Several pages") { [weak self] in self?.flipSeveral() }
        style(finish, "Done") { [weak self] in self?.close(self?.pages) }
        finish.isHidden = true
        shutter.configuration?.imagePadding = 8
        for button in [cancel, light, more] {
            button.configuration?.baseForegroundColor = .white
            button.configuration?.baseBackgroundColor = UIColor(white: 0.1, alpha: 0.7)
        }

        let top = UIStackView(arrangedSubviews: [cancel, UIView(), light, more])
        top.spacing = 8
        let bottom = UIStackView(arrangedSubviews: [shutter, finish])
        bottom.spacing = 8
        bottom.distribution = .fillEqually
        for part in [top, hint, bottom] as [UIView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
            part.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16).isActive = true
            part.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16).isActive = true
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            bottom.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            shutter.heightAnchor.constraint(equalToConstant: 64),
            hint.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -16)
        ])
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(focus)))
        work.async { [weak self] in self?.setUp() }
    }

    private func style(_ button: UIButton, _ title: String, _ action: @escaping () -> Void) {
        button.configuration?.title = title
        button.configuration?.cornerStyle = .capsule
        button.configuration?.buttonSize = .large
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview.frame = view.bounds
    }

    private func setUp() {
        session.beginConfiguration()
        session.sessionPreset = .photo
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input), session.canAddOutput(output)
        else {
            session.commitConfiguration()
            return onMain { [weak self] in self?.hint.text = "The camera isn't working." }
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        self.camera = camera
        settle(at: nil)
        session.startRunning()
        onMain { [weak self] in self?.light.isHidden = !camera.hasTorch }
    }

    private func settle(at point: CGPoint?) {
        guard let camera = camera, (try? camera.lockForConfiguration()) != nil else { return }
        if let point = point, camera.isFocusPointOfInterestSupported { camera.focusPointOfInterest = point }
        if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
        if camera.isAutoFocusRangeRestrictionSupported { camera.autoFocusRangeRestriction = .near }
        camera.unlockForConfiguration()
    }

    @objc private func focus(_ tap: UITapGestureRecognizer) {
        let point = preview.captureDevicePointConverted(fromLayerPoint: tap.location(in: view))
        work.async { [weak self] in self?.settle(at: point) }
    }

    private func flipLight() {
        guard let camera = camera, camera.hasTorch, (try? camera.lockForConfiguration()) != nil else { return }
        camera.torchMode = camera.torchMode == .on ? .off : .on
        light.configuration?.title = camera.torchMode == .on ? "Light on" : "Light"
        camera.unlockForConfiguration()
    }

    private func flipSeveral() {
        takesSeveral.toggle()
        more.configuration?.title = takesSeveral ? "One page" : "Several pages"
        hint.text = takesSeveral ? "Tap Read for each page, then Done." : "Fill the screen with the words."
    }

    private func take() {
        guard session.isRunning, shutter.isEnabled else { return }
        shutter.isEnabled = false
        shutter.configuration?.showsActivityIndicator = true
        shutter.configuration?.title = "Reading…"
        output.connection(with: .video)?.videoOrientation = .portrait
        output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let image = photo.fileDataRepresentation().flatMap { UIImage(data: $0) }
        guard let image = image else { return onMain { [weak self] in self?.got("") } }
        TextReader.read(image) { [weak self] text in self?.got(text) }
    }

    private func got(_ text: String) {
        guard !isDone else { return }
        shutter.isEnabled = true
        shutter.configuration?.showsActivityIndicator = false
        shutter.configuration?.title = "Read"
        guard text.contains(where: { $0.isLetter }) else {
            hint.text = "I couldn't read that. Move closer, hold still, and try the light."
            return
        }
        pages.append(text)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        guard takesSeveral else { return close(pages) }
        finish.isHidden = false
        hint.text = pages.count == 1 ? "1 page so far." : "\(pages.count) pages so far."
    }

    private func close(_ pages: [String]?) {
        guard !isDone else { return }
        isDone = true
        work.async { [session] in session.stopRunning() } // this also turns the light off
        dismiss(animated: true) { [onDone] in onDone?(pages) }
    }
}
