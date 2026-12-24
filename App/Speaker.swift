import AVFoundation

/// Speaks with the iPhone's own voices, or with the one inside the app.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    /// Called on the main thread with the job's number and "start", "end" or "error".
    var onEvent: ((Int, String) -> Void)? { didSet { natural.onEvent = onEvent } }
    /// How loud the voice inside the app is right now, from 0 to 1.
    var onLevel: ((Double) -> Void)? { didSet { natural.onLevel = onLevel } }

    private let natural = NaturalVoice()
    private let trial = NaturalVoice() // for trying it in the settings

    private let synthesizer = AVSpeechSynthesizer()
    private let sampler = AVSpeechSynthesizer() // for trying voices in the settings
    private var jobs: [ObjectIdentifier: (id: Int, utterance: AVSpeechUtterance)] = [:]

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: Voices

    /// English voices on this phone, best first.
    private(set) static var voices = findVoices()

    /// Looks again, in case a voice was downloaded since.
    static func refreshVoices() { voices = findVoices() }

    private static func findVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .sorted { a, b in
                let left = rank(a), right = rank(b)
                return left == right ? a.name < b.name : left > right
            }
    }

    /// The chosen iPhone voice, or the best one when none was chosen or it's gone.
    static func chosenVoice() -> AVSpeechSynthesisVoice? {
        if let id = Settings.voice, id != Settings.piVoice, id != Settings.ownVoice, let voice = AVSpeechSynthesisVoice(identifier: id) {
            return voice
        }
        return voices.first
    }

    private static func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
        var points = 0
        switch voice.quality {
        case .premium: points += 200
        case .enhanced: points += 100
        default: break
        }
        // The robotic and joke voices go to the end of the list.
        if voice.identifier.contains("eloquence") || voice.identifier.contains("speech.synthesis.voice") { points -= 50 }
        if voice.language == "en-US" { points += 10 }
        if voice.gender == .female { points += 5 }
        return points
    }

    // MARK: Speaking

    func speak(id: Int, text: String, rate: Double, pitch: Double, volume: Double) {
        if Settings.voice == Settings.ownVoice, OfflineSpeech.hasVoice {
            return natural.speak(id: id, text: text, rate: rate, volume: volume)
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Speaker.chosenVoice()
        utterance.rate = Speaker.phoneRate(rate)
        utterance.pitchMultiplier = Float(min(max(pitch, 0.5), 2))
        utterance.volume = Float(min(max(volume, 0), 1))
        Session.play()
        jobs[ObjectIdentifier(utterance)] = (id, utterance)
        synthesizer.speak(utterance)
    }

    /// Plays a short sample. Call `pause` first so it doesn't talk over an answer.
    func sample(_ voice: AVSpeechSynthesisVoice) {
        stopSample()
        let utterance = AVSpeechUtterance(string: "Hello! This is how I sound.")
        utterance.voice = voice
        Session.play()
        sampler.speak(utterance)
    }

    /// The same, for the voice inside the app.
    func sampleOwn() {
        stopSample()
        trial.speak(id: -1, text: "Hello! This is how I sound. I live inside the app.", rate: 1, volume: 1)
    }

    func stopSample() {
        trial.stop()
        if sampler.isSpeaking { sampler.stopSpeaking(at: .immediate) }
    }

    /// Stops everything. The page isn't told, because it asked for this.
    func stop() {
        natural.stop()
        jobs.removeAll()
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    /// Gives up on a job that never started. Anything waiting behind it is
    /// reported to the page as an error, so nothing is left hanging.
    func skip(id: Int) {
        natural.skip(id: id)
        guard jobs.values.contains(where: { $0.id == id }) else { return }
        for (key, job) in jobs where job.id == id { jobs[key] = nil }
        synthesizer.stopSpeaking(at: .immediate)
    }

    func pause() { synthesizer.pauseSpeaking(at: .immediate); natural.pause() }
    func resume() { synthesizer.continueSpeaking(); natural.resume() }

    /// Web pages count speed from 0.1 to 10 with 1 as normal. The iPhone counts from 0 to 1.
    private static func phoneRate(_ rate: Double) -> Float {
        let normal = AVSpeechUtteranceDefaultSpeechRate
        let fastest = AVSpeechUtteranceMaximumSpeechRate
        let rate = Float(rate)
        let result = rate < 1 ? rate * normal : normal + (rate - 1) * (fastest - normal)
        return min(max(result, AVSpeechUtteranceMinimumSpeechRate), fastest)
    }

    // MARK: AVSpeechSynthesizerDelegate

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        report(utterance, "start")
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        report(utterance, "end")
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        report(utterance, "error")
    }

    private func report(_ utterance: AVSpeechUtterance, _ event: String) {
        let key = ObjectIdentifier(utterance)
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let job = self.jobs[key] else { return }
            if event != "start" { self.jobs[key] = nil }
            self.onEvent?(job.id, event)
        }
    }
}
