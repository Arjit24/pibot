import AVFoundation

/// Speaks with the voice inside the app, sentence by sentence, and tells the page how loud it is
/// so the mouth can move with the words.
final class NaturalVoice: NSObject, AVAudioPlayerDelegate {
    var onEvent: ((Int, String) -> Void)?
    var onLevel: ((Double) -> Void)?

    private struct Job {
        let id: Int
        var left: [String]
        let speed: Float
        let volume: Float
        var started = false
    }

    private var jobs: [Job] = []
    private var ready: [Data] = []
    private var isMaking = false
    private var player: AVAudioPlayer?
    private var meter: Timer?
    private var turn = 0 // goes up on every stop, so late sounds are dropped
    private var isPaused = false

    func speak(id: Int, text: String, rate: Double, volume: Double) {
        let sentences = NaturalVoice.sentences(text)
        guard !sentences.isEmpty else {
            onMain { self.onEvent?(id, "start"); self.onEvent?(id, "end") }
            return
        }
        jobs.append(Job(id: id, left: sentences, speed: Float(min(max(rate, 0.6), 1.5)), volume: Float(min(max(volume, 0), 1))))
        make()
    }

    static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .localized]) { part, _, _, _ in
            guard let part = part?.trimmingCharacters(in: .whitespacesAndNewlines),
                  part.rangeOfCharacter(from: .alphanumerics) != nil
            else { return }
            out.append(part)
        }
        return out
    }

    /// Makes the next sentence while the one before it plays.
    private func make() {
        guard !isMaking, ready.count < 2, let job = jobs.first, let next = job.left.first else { return }
        isMaking = true
        jobs[0].left.removeFirst()
        let mine = turn
        OfflineSpeech.say(next, speed: job.speed) { [weak self] wav in
            guard let self = self, self.turn == mine else { return }
            self.isMaking = false
            if let wav = wav { self.ready.append(wav) } else if let now = self.jobs.first, !now.started, now.left.isEmpty, self.ready.isEmpty {
                return self.finish("error")
            }
            self.playNext()
            self.make()
        }
    }

    private func playNext() {
        guard player == nil, !isPaused, !jobs.isEmpty else { return }
        guard !ready.isEmpty else {
            if jobs[0].left.isEmpty && !isMaking { finish("end") }
            return
        }
        let wav = ready.removeFirst()
        Session.play()
        guard let next = try? AVAudioPlayer(data: wav) else { return playNext() }
        next.delegate = self
        next.volume = jobs[0].volume
        next.isMeteringEnabled = true
        player = next
        next.play()
        if !jobs[0].started {
            jobs[0].started = true
            onEvent?(jobs[0].id, "start")
        }
        if meter == nil {
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.measure() }
            RunLoop.main.add(timer, forMode: .common)
            meter = timer
        }
        make()
    }

    private func measure() {
        guard let player = player, player.isPlaying else { onLevel?(0); return }
        player.updateMeters()
        onLevel?(Double(min(1, pow(10, player.averagePower(forChannel: 0) / 20) * 5)))
    }

    func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        onMain { [weak self] in
            guard let self = self, self.player === finished else { return }
            self.player = nil
            self.onLevel?(0)
            let mine = self.turn
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                if self.turn == mine { self.playNext(); self.make() }
            }
        }
    }

    private func finish(_ event: String) {
        guard !jobs.isEmpty else { return }
        let job = jobs.removeFirst()
        if jobs.isEmpty { meter?.invalidate(); meter = nil }
        onEvent?(job.id, event)
        make()
    }

    func stop() {
        turn += 1
        jobs.removeAll()
        ready.removeAll()
        isMaking = false
        isPaused = false
        player?.stop()
        player = nil
        meter?.invalidate()
        meter = nil
    }

    func skip(id: Int) {
        guard jobs.contains(where: { $0.id == id }) else { return }
        let waiting = jobs.filter { $0.id != id }
        stop()
        waiting.forEach { onEvent?($0.id, "error") }
    }

    func pause() { isPaused = true; player?.pause() }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        if let player = player { player.play() } else { playNext() }
    }
}
