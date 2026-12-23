import AVFoundation
import UIKit
import WebKit

/// Pibot's page from the Pi, full screen, with a plain message when the Pi can't be found.
final class PibotViewController: UIViewController {
    private let speaker = Speaker()
    private let missing = MissingView()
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

        makeWebView()

        missing.onRetry = { [weak self] in self?.load() }
        missing.onSettings = { [weak self] in self?.showSettings() }
        missing.isHidden = true
        fill(missing)

        // Hold two fingers on the screen to open the settings.
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.numberOfTouchesRequired = 2
        hold.minimumPressDuration = 0.8
        hold.delegate = self
        view.addGestureRecognizer(hold)

        NotificationCenter.default.addObserver(
            self, selector: #selector(cameBack), name: UIApplication.willEnterForegroundNotification, object: nil)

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
        setup.applicationNameForUserAgent = "PibotApp/1"
        setup.userContentController.add(self, name: "pibot")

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
        missing.isLooking = false
        missing.isHidden = false
        retry?.invalidate()
        retry = Timer.scheduledTimer(
            timeInterval: 10, target: self, selector: #selector(load), userInfo: nil, repeats: false)
    }

    @objc private func cameBack() {
        Speaker.refreshVoices()
        if isLoaded { tellPageAboutVoice() } else { load() }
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
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        retry?.invalidate()
        missing.isHidden = true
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
