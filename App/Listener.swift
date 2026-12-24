import AVFoundation
import Speech

/// Hold to talk. Tries Apple's own recognition first, only if it works without the internet,
/// and otherwise uses the model inside the app.
final class Listener {
    /// Called on the main thread while the person is talking.
    var onPartial: ((String) -> Void)?
    var onLevel: ((Double) -> Void)?

    private var engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var samples: [Float] = []
    private let lock = NSLock()
    private var partial = ""
    private var appleIsDone = false
    private var whenAppleIsDone: (() -> Void)?
    private(set) var isListening = false

    private static let longest = 28 * 16000 // the model in the app hears about this much at once

    // MARK: Permission

    private static func microphone(_ done: @escaping (Result<Bool, Say>) -> Void) {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted: done(.success(true))
        case .undetermined:
            session.requestRecordPermission { ok in
                onMain { done(ok ? .success(false) : .failure(off)) }
            }
        default: done(.failure(off))
        }
    }

    private static let off = Say("I can't use the microphone. Allow it on the phone: Settings > Pibot > Microphone.")

    /// Asks about Apple's recognition only when this phone can do it without the internet.
    private var shouldAskApple: Bool {
        Settings.ear != Settings.ownEar && recognizer?.supportsOnDeviceRecognition == true
            && SFSpeechRecognizer.authorizationStatus() == .notDetermined
    }

    private func askApple(_ done: @escaping () -> Void) {
        guard shouldAskApple else { return done() }
        SFSpeechRecognizer.requestAuthorization { _ in onMain(done) }
    }

    private var canUseApple: Bool {
        Settings.ear != Settings.ownEar && SFSpeechRecognizer.authorizationStatus() == .authorized
            && recognizer?.supportsOnDeviceRecognition == true && recognizer?.isAvailable == true
    }

    // MARK: Listening

    func start(hints: [String], done: @escaping Answer) {
        guard !isListening else { return done(.failure(Say("I'm already listening."))) }
        Listener.microphone { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let say): done(.failure(say))
            case .success(false):
                // The question covered the screen, so the finger isn't on the button any more.
                self.askApple { done(.failure(Say("Now hold the button, and talk."))) }
                OfflineSpeech.warmUpEar()
            case .success(true):
                if self.shouldAskApple {
                    return self.askApple { done(.failure(Say("Now hold the button, and talk."))) }
                }
                do {
                    try self.begin(hints)
                    done(.success([:]))
                } catch {
                    self.end()
                    done(.failure(Say("The microphone didn't start. Try once more.")))
                }
            }
        }
    }

    private func begin(_ hints: [String]) throws {
        partial = ""
        appleIsDone = true
        whenAppleIsDone = nil
        lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock()
        try Session.listen()

        if canUseApple, let recognizer = recognizer {
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.contextualStrings = hints
            self.request = request
            appleIsDone = false
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                onMain {
                    guard let self = self, self.request === request else { return }
                    if let result = result {
                        self.partial = result.bestTranscription.formattedString
                        if self.isListening { self.onPartial?(self.partial) }
                    }
                    if error != nil || result?.isFinal == true {
                        self.appleIsDone = true
                        self.whenAppleIsDone?()
                    }
                }
            }
        }

        engine = AVAudioEngine() // a fresh one always knows the microphone's current format
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let plain = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: plain)
        else { throw Say("no microphone") }
        let request = self.request
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            request?.append(buffer)
            self?.keep(buffer, converter, plain)
        }
        engine.prepare()
        try engine.start()
        isListening = true
    }

    private func keep(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter, _ plain: AVAudioFormat) {
        let room = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: plain, frameCapacity: room) else { return }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard let data = out.floatChannelData?[0], out.frameLength > 0 else { return }
        let new = UnsafeBufferPointer(start: data, count: Int(out.frameLength))
        var power: Float = 0
        for x in new { power += x * x }
        let level = Double(min(1, (power / Float(new.count)).squareRoot() * 9))
        lock.lock()
        if samples.count < Listener.longest { samples.append(contentsOf: new) }
        lock.unlock()
        onMain { [weak self] in self?.onLevel?(level) }
    }

    /// The button was let go. Gives the text, which is empty when nothing was understood.
    func stop(done: @escaping Answer) {
        guard isListening else { return done(.success(["text": ""])) }
        // People let go a moment too early, so keep the last bit.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self else { return }
            self.isListening = false
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
            self.request?.endAudio()
            Session.stopListening()
            self.lock.lock(); let heard = self.samples; self.lock.unlock()

            var answered = false
            let finish = { [weak self] in
                guard let self = self, !answered else { return }
                answered = true
                self.whenAppleIsDone = nil
                let apple = self.partial.trimmingCharacters(in: .whitespacesAndNewlines)
                self.end()
                if !apple.isEmpty { return done(.success(["text": apple, "by": "apple"])) }
                guard Listener.hasVoice(heard) else { return done(.success(["text": ""])) }
                OfflineSpeech.hear(heard) { done(.success(["text": $0, "by": "app"])) }
            }
            if self.appleIsDone { return finish() }
            self.whenAppleIsDone = finish
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: finish)
        }
    }

    func cancel() {
        guard isListening else { return }
        isListening = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        end()
        Session.stopListening()
    }

    private func end() {
        task?.cancel()
        task = nil
        request = nil
        appleIsDone = true
        if !isListening { Session.stopListening() }
    }

    /// Models make up words when they hear only silence, so check that someone spoke.
    static func hasVoice(_ samples: [Float]) -> Bool {
        guard samples.count > 4000 else { return false }
        var loudest: Float = 0
        var at = 0
        while at + 800 <= samples.count {
            var power: Float = 0
            for i in at..<(at + 800) { power += samples[i] * samples[i] }
            loudest = max(loudest, (power / 800).squareRoot())
            at += 800
        }
        return loudest > 0.006
    }
}
