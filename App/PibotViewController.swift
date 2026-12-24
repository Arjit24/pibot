import AVFoundation
import UIKit
import WebKit

/// Pibot's page from the Pi, full screen, with a plain message when the Pi can't be found.
final class PibotViewController: UIViewController {
    private let speaker = Speaker()
    private let missing = MissingView()
    private let volume = PhoneVolume()
    private let phone = Phone()
    private let sounds = SoundPlayer()
    private let listener = Listener()
    private let faces = FaceWatcher()
    private lazy var alarms = Alarms(volume: volume)
    private let ring = RingView()
    private var waitingFile: URL?
    private var pickDone: Answer?
    private var isRingSeen = false
    private var webView: WKWebView!
    private var retry: Timer?
    private var isLoaded = false

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        speaker.onEvent = { [weak self] id, event in
            self?.webView.evaluateJavaScript("window.pibotApp && pibotApp.event(\(id), '\(event)')")
        }
        speaker.onLevel = { [weak self] level in self?.tell("loud", ["level": level]) }
        listener.onPartial = { [weak self] text in self?.tell("listen", ["text": text]) }
        listener.onLevel = { [weak self] level in self?.tell("listen", ["level": level]) }
        sounds.onDone = { [weak self] in self?.tell("sound", ["done": true]) }
        faces.onFace = { [weak self] x, y, seen in self?.tell("face", ["x": x, "y": y, "seen": seen]) }
        faces.onStop = { [weak self] why in self?.tell("stopped", ["what": "face", "why": why]) }

        volume.host = view
        makeWebView()

        missing.onRetry = { [weak self] in self?.load() }
        missing.onSettings = { [weak self] in self?.showSettings() }
        missing.isHidden = true
        fill(missing)

        ring.isHidden = true
        fill(ring)
        ring.onAnswer = { [weak self] minutes in self?.alarms.stop(snooze: minutes) }
        alarms.onRing = { [weak self] list in self?.rang(list) }
        alarms.onQuiet = { [weak self] in self?.quieted() }

        // Hold two fingers on the screen to open the settings.
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.numberOfTouchesRequired = 2
        hold.minimumPressDuration = 0.8
        hold.delegate = self
        view.addGestureRecognizer(hold)

        NotificationCenter.default.addObserver(
            self, selector: #selector(cameBack), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(leaving), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(isBack), name: UIApplication.didBecomeActiveNotification, object: nil)

        load()
    }

    private func fill(_ child: UIView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: view.topAnchor),
            child.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            child.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    // MARK: The page

    private func makeWebView() {
        let setup = WKWebViewConfiguration()
        setup.allowsInlineMediaPlayback = true
        setup.mediaTypesRequiringUserActionForPlayback = [] // alarms must ring without a tap first
        setup.applicationNameForUserAgent = "PibotApp/2"
        setup.userContentController.add(self, name: "pibot")
        setup.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "pibotAsk")

        webView = WKWebView(frame: .zero, configuration: setup)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        fill(webView)
    }

    /// Puts the voice bridge in front of the page's own code.
    private func addBridge() {
        guard let file = Bundle.main.url(forResource: "bridge", withExtension: "js"),
              let bridge = try? String(contentsOf: file, encoding: .utf8)
        else { return }
        let scripts = webView.configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(
            source: "window.__pibotSetup = \(voiceSetup());\n" + bridge,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
    }

    private func voiceSetup() -> String {
        let chosen = Speaker.chosenVoice()?.identifier
        let setup: [String: Any] = [
            "speaker": Settings.voice == Settings.piVoice ? "pi" : "phone",
            "can": ["listen": true, "camera": true, "files": true, "alarms": true, "sound": true,
                    "screen": true, "buzz": true, "share": true, "face": true, "device": true],
            "voices": Speaker.voices.map {
                ["id": $0.identifier, "name": $0.name, "lang": $0.language, "chosen": $0.identifier == chosen] as [String: Any]
            }
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: setup),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }

    @objc private func load() {
        retry?.invalidate()
        missing.isLooking = true
        addBridge()
        webView.load(URLRequest(url: Settings.address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10))
    }

    private func showMissing() {
        isLoaded = false
        speaker.stop()
        listener.cancel()
        faces.stop()
        phone.restoreBrightness()
        missing.isLooking = false
        missing.isHidden = false
        missing.upcoming = alarms.next
        if !alarms.ringing.isEmpty { rang(alarms.ringing) }
        retry?.invalidate()
        retry = Timer.scheduledTimer(
            timeInterval: 10, target: self, selector: #selector(load), userInfo: nil, repeats: false)
    }

    @objc private func cameBack() {
        Speaker.refreshVoices()
        if isLoaded { tellPageAboutVoice() } else { load() }
    }

    @objc private func leaving() {
        listener.cancel()
        phone.leaving()
    }

    @objc private func isBack() {
        phone.comingBack()
        sounds.carryOn()
    }

    /// Tells the page about something that happened by itself.
    private func tell(_ name: String, _ details: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: details), let text = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.pibotApp && pibotApp.fire('\(name)', \(text))")
    }

    // MARK: Alarms

    private func rang(_ list: [Alarms.Alarm]) {
        sounds.quieter(true)
        isRingSeen = false
        if isLoaded {
            // If the page doesn't show it, for example because it's stuck, the app does.
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
                guard let self = self, !self.isRingSeen, !self.alarms.ringing.isEmpty else { return }
                self.showRing(self.alarms.ringing)
            }
            tell("alarm", ["alarms": list.map { ["id": $0.id, "label": $0.label, "kind": $0.kind, "due": $0.ref] as [String: Any] }])
        } else {
            showRing(list)
        }
    }

    private func showRing(_ list: [Alarms.Alarm]) {
        ring.show(list)
        ring.isHidden = false
        if UIScreen.main.brightness < 0.4 { phone.setBrightness(0.6) }
    }

    private func quieted() {
        sounds.quieter(false)
        if !ring.isHidden { phone.restoreBrightness() }
        ring.isHidden = true
        missing.upcoming = alarms.next
    }

    // MARK: Files

    /// A file sent to Pibot, for example with AirDrop.
    func receive(_ url: URL) {
        waitingFile = url
        tell("file", ["waiting": true])
    }

    private func open(_ url: URL, done: @escaping Answer) {
        TextReader.open(url, progress: { [weak self] page, count in
            self?.tell("file", ["page": page, "of": count])
        }, done: done)
    }

    private func tellPageAboutVoice() {
        addBridge() // for the next time the page reloads itself
        webView.evaluateJavaScript("window.pibotApp && pibotApp.update(\(voiceSetup()))")
    }

    // MARK: Settings

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { showSettings() }
    }

    private func showSettings() {
        guard presentedViewController == nil else { return }
        Speaker.refreshVoices()
        speaker.pause()
        let settings = SettingsViewController(speaker: speaker)
        settings.onClose = { [weak self] addressChanged in
            guard let self = self else { return }
            self.speaker.stopSample()
            self.speaker.resume()
            if addressChanged || !self.isLoaded { self.load() } else { self.tellPageAboutVoice() }
        }
        present(UINavigationController(rootViewController: settings), animated: true)
    }
}

// MARK: - Messages from the page

extension PibotViewController: WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String
        else { return }
        let id = (body["id"] as? NSNumber)?.intValue ?? 0

        switch type {
        case "speak":
            speaker.speak(
                id: id,
                text: body["text"] as? String ?? "",
                rate: (body["rate"] as? NSNumber)?.doubleValue ?? 1,
                pitch: (body["pitch"] as? NSNumber)?.doubleValue ?? 1,
                volume: (body["volume"] as? NSNumber)?.doubleValue ?? 1)
        case "skip": speaker.skip(id: id)
        case "stop": speaker.stop()
        case "pause": speaker.pause()
        case "resume": speaker.resume()
        case "settings": showSettings()
        default: break
        }
    }
}

// MARK: - Things the page asks the phone to do

extension PibotViewController: WKScriptMessageHandlerWithReply {
    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any], let type = body["type"] as? String else {
            return replyHandler(nil, "I didn't understand that.")
        }
        var isAnswered = false
        answer(type, body["details"] as? [String: Any] ?? [:]) { result in
            guard !isAnswered else { return }
            isAnswered = true
            switch result {
            case .success(let details): replyHandler(details, nil)
            case .failure(let say): replyHandler(nil, say.words)
            }
        }
    }

    private func answer(_ type: String, _ details: [String: Any], _ done: @escaping Answer) {
        switch type {
        case "listen.start":
            sounds.quieter(true)
            listener.start(hints: details["hints"] as? [String] ?? Self.hints) { [weak self] result in
                if case .failure = result { self?.sounds.quieter(false) }
                done(result)
            }
        case "listen.stop":
            listener.stop { [weak self] result in
                self?.sounds.quieter(false)
                done(result)
            }
        case "listen.cancel":
            listener.cancel()
            sounds.quieter(false)
            done(.success([:]))

        case "camera.read": readWithCamera(done)
        case "file.open": pickFile(done)
        case "file.waiting":
            guard let url = waitingFile else { return done(.success([:])) }
            waitingFile = nil
            open(url) { result in
                try? FileManager.default.removeItem(at: url) // the copy iOS made for Pibot, not the original
                done(result)
            }

        case "alarms.set": alarms.set(details["alarms"] as? [[String: Any]] ?? [], done: done)
        case "alarms.stop":
            alarms.stop(snooze: Int(details.number("snooze") ?? 0))
            done(.success([:]))
        case "alarms.seen":
            isRingSeen = true
            done(.success([:]))
        case "alarms.done": done(.success(["done": alarms.reports()]))
        case "alarms.clear":
            alarms.clear(Int(details.number("count") ?? 0))
            done(.success([:]))

        case "sound.play": sounds.play(details, from: Settings.address, done: done)
        case "sound.volume":
            sounds.set(volume: details.number("volume"), limit: details.number("limit"))
            done(.success([:]))
        case "sound.stop":
            sounds.stop()
            done(.success([:]))

        case "screen.set":
            if let value = details.number("brightness") { phone.setBrightness(value) }
            done(.success([:]))
        case "screen.restore":
            phone.restoreBrightness()
            done(.success([:]))
        case "buzz":
            phone.buzz(details.text("kind"))
            done(.success([:]))
        case "share": share(details, done)
        case "face.start": faces.start(done: done)
        case "face.stop":
            faces.stop()
            done(.success([:]))
        case "device": done(.success(Phone.state()))
        #if SELFTEST
        case "test.check": SelfTest.check(details.text("name"), details.flag("ok"), details.text("detail")); done(.success([:]))
        case "test.done": SelfTest.finish(nil)
        case "test.ring": rang([Alarms.Alarm(id: 1, label: "Tea", kind: "timer", ref: 5, due: 5, days: nil, every: 0)]); done(.success([:]))
        #endif
        default: done(.failure(Say("This version of the app can't do that yet.")))
        }
    }

    /// Words that Apple's recognition would otherwise get wrong.
    private static let hints = ["Pibot", "lullaby", "tic-tac-toe", "trivia", "white noise", "remind me", "timer", "milliliters", "tablespoons"]

    private func readWithCamera(_ done: @escaping Answer) {
        guard presentedViewController == nil else { return done(.success(["cancelled": true])) }
        CameraViewController.ask { [weak self] ok in
            guard let self = self else { return }
            guard ok else { return done(.failure(Say("I can't use the camera. Allow it on the phone: Settings > Pibot > Camera."))) }
            let wasWatching = self.faces.isOn
            self.faces.stop()
            let camera = CameraViewController()
            camera.modalPresentationStyle = .fullScreen
            camera.onDone = { [weak self] pages in
                if wasWatching { self?.faces.start { _ in } }
                done(.success(pages.map { ["pages": $0] } ?? ["cancelled": true]))
            }
            self.present(camera, animated: true)
        }
    }

    private func pickFile(_ done: @escaping Answer) {
        guard presentedViewController == nil else { return done(.success(["cancelled": true])) }
        pickDone = done
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: TextReader.types, asCopy: true)
        picker.delegate = self
        picker.presentationController?.delegate = self
        present(picker, animated: true)
    }

    private func share(_ details: [String: Any], _ done: @escaping Answer) {
        guard presentedViewController == nil, let url = Phone.fileToShare(details) else {
            return done(.failure(Say("I couldn't share that.")))
        }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, isShared, _, _ in
            try? FileManager.default.removeItem(at: url)
            done(.success(["shared": isShared]))
        }
        present(sheet, animated: true)
    }
}

extension PibotViewController: UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let done = pickDone else { return }
        pickDone = nil
        guard let url = urls.first else { return done(.success(["cancelled": true])) }
        open(url, done: done)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { cancelPick() }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { cancelPick() }

    private func cancelPick() {
        pickDone?(.success(["cancelled": true]))
        pickDone = nil
    }
}

// MARK: - Loading

extension PibotViewController: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        // The app shows Pibot and nothing else.
        let url = action.request.url
        let isPibot = url?.host == Settings.address.host && url?.port == Settings.address.port
        decisionHandler(isPibot ? .allow : .cancel)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        if let answer = response.response as? HTTPURLResponse, answer.statusCode >= 400 {
            decisionHandler(.cancel)
            showMissing()
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        speaker.stop() // the old page is gone, so nothing is waiting for its speech
        listener.cancel()
        faces.stop()
        phone.restoreBrightness()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        retry?.invalidate()
        missing.isHidden = true
        if !alarms.ringing.isEmpty {
            ring.isHidden = true
            rang(alarms.ringing)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        load() // iOS closed the page to free memory
    }

    private func failed(_ error: Error) {
        let error = error as NSError
        // These mean a load was replaced or stopped on purpose, not that the Pi is missing.
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" && error.code == 102 { return }
        showMissing()
    }
}

// MARK: - Pop-ups from the page, which a web view leaves out by default

extension PibotViewController: WKUIDelegate {
    func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void
    ) {
        guard presentedViewController == nil else { return completionHandler() }
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
        guard presentedViewController == nil else { return completionHandler(false) }
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }
}

extension PibotViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }
}
