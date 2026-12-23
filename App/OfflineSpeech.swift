import Foundation

/// The speech models inside the app. They need no internet and no help from the Pi.
/// Each is loaded the first time it's used, because together they take about 200 MB of memory.
enum OfflineSpeech {
    private static let work = DispatchQueue(label: "pibot.speech", qos: .userInitiated)
    private static var ear: UnsafeRawPointer?
    private static var voice: UnsafeRawPointer?

    private static func folder(_ name: String) -> String? {
        Bundle.main.url(forResource: name, withExtension: nil)?.path
    }

    static var hasEar: Bool { folder("ear") != nil }
    static var hasVoice: Bool { folder("voice") != nil }

    /// Loads the listening model ahead of time, so the first answer isn't slow.
    static func warmUpEar() {
        work.async { _ = openEar() }
    }

    private static func openEar() -> UnsafeRawPointer? {
        if ear == nil, let path = folder("ear") { ear = pibot_ear_open(path) }
        return ear
    }

    /// Turns 16 kHz mono sound into text. `done` runs on the main thread.
    static func hear(_ samples: [Float], done: @escaping (String) -> Void) {
        work.async {
            var text = ""
            if let ear = openEar() {
                samples.withUnsafeBufferPointer { buffer in
                    if let words = pibot_ear_hear(ear, buffer.baseAddress, Int32(buffer.count)) {
                        text = String(cString: words)
                        pibot_free(words)
                    }
                }
            }
            onMain { done(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    /// Makes the sound for one sentence. `done` runs on the main thread, with nil when it can't.
    static func say(_ text: String, speed: Float, done: @escaping (_ wav: Data?) -> Void) {
        work.async {
            var result: Data?
            if voice == nil, let path = folder("voice") { voice = pibot_voice_open(path) }
            if let voice = voice {
                var count: Int32 = 0, rate: Int32 = 0
                if let samples = pibot_voice_say(voice, text, speed, &count, &rate) {
                    result = wav(UnsafeBufferPointer(start: samples, count: Int(count)), rate: Int(rate))
                    pibot_free(samples)
                }
            }
            onMain { done(result) }
        }
    }


    /// Evens out the loudness, trims silence, and wraps the samples in a WAV file.
    static func wav(_ samples: UnsafeBufferPointer<Float>, rate: Int) -> Data? {
        guard let first = samples.firstIndex(where: { abs($0) > 0.004 }),
              let last = samples.lastIndex(where: { abs($0) > 0.004 })
        else { return nil }
        let from = max(0, first - 400), to = min(samples.count, last + 1600)
        var power: Float = 0
        for i in from..<to { power += samples[i] * samples[i] }
        let gain = min(3, 0.11 / ((power / Float(to - from)).squareRoot() + 0.000_001))
        var bytes = Data(capacity: 44 + (to - from) * 2)
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        let size = UInt32((to - from) * 2)
        bytes.append(contentsOf: "RIFF".utf8); put(36 + size); bytes.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        bytes.append(contentsOf: "data".utf8); put(size)
        for i in from..<to { put(Int16(max(-0.97, min(0.97, samples[i] * gain)) * 32767)) }
        return bytes
    }
}
