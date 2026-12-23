import AVFoundation

/// One place that decides how the phone's sound works, so the parts don't fight over it.
enum Session {
    /// Lets Pibot be heard even when the side switch is on silent, and mixes with the page's own sounds.
    static func play() {
        guard !isListening else { return }
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback {
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        try? session.setActive(true)
    }

    private(set) static var isListening = false

    static func listen() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers, .allowBluetoothA2DP])
        try session.setActive(true)
        isListening = true
    }

    static func stopListening() {
        guard isListening else { return }
        isListening = false
        play()
    }
}
