import AVFoundation
import MediaPlayer
import UIKit

/// Plays rain, lullabies and animal sounds, with a limit on the loudness and a timer.
final class SoundPlayer: NSObject {
    /// Called when a sound stops by itself, because its time was up.
    var onDone: (() -> Void)?

    private var loop: AVAudioPlayer?
    private var effects: [AVAudioPlayer] = []
    private var saved: [String: Data] = [:]
    private var volume: Float = 0.3
    private var limit: Float = 0.6
    private var isQuieter = false
    private var ending: Timer?
    private var watcher: NSKeyValueObservation?

    override init() {
        super.init()
        // If someone turns the phone up, the limit still holds.
        watcher = AVAudioSession.sharedInstance().observe(\.outputVolume) { [weak self] _, _ in
            onMain { self?.apply(0.2) }
        }
    }

    /// The part of `wanted` that keeps the sound under the limit at the phone's volume right now.
    static func allowed(_ wanted: Float, limit: Float, phone: Float) -> Float {
        guard phone > limit, phone > 0 else { return wanted }
        let share = limit / phone
        return min(wanted, share * share)
    }

    private func level(_ wanted: Float) -> Float {
        SoundPlayer.allowed(wanted, limit: limit, phone: AVAudioSession.sharedInstance().outputVolume) * (isQuieter ? 0.12 : 1)
    }

    private func apply(_ seconds: TimeInterval) { loop?.setVolume(level(volume), fadeDuration: seconds) }

    func play(_ details: [String: Any], from page: URL, done: @escaping Answer) {
        if let text = details["data"] as? String {
            guard let data = Data(base64Encoded: text) else { return done(.failure(Say("That sound is damaged."))) }
            return start(data, details, done)
        }
        let path = details.text("url")
        guard let url = URL(string: path, relativeTo: page), url.host == page.host, url.port == page.port else {
            return done(.failure(Say("That sound isn't on the Pi.")))
        }
        if let data = saved[path] { return start(data, details, done) }
        URLSession.shared.dataTask(with: url) { [weak self] data, answer, _ in
            onMain {
                guard let data = data, (answer as? HTTPURLResponse)?.statusCode == 200 else {
                    return done(.failure(Say("That sound didn't load.")))
                }
                self?.saved[path] = data
                self?.start(data, details, done)
            }
        }.resume()
    }

    private func start(_ data: Data, _ details: [String: Any], _ done: Answer) {
        Session.play()
        guard let player = try? AVAudioPlayer(data: data) else { return done(.failure(Say("I can't play that sound."))) }
        if let new = details.number("limit") { limit = Float(min(max(new, 0.05), 1)) }
        let wanted = Float(min(max(details.number("volume") ?? 0.3, 0), 1))

        if details.flag("effect") {
            effects.removeAll { !$0.isPlaying }
            player.volume = level(wanted)
            effects.append(player)
            player.play()
            return done(.success(["seconds": player.duration]))
        }
        stop()
        volume = wanted
        loop = player
        player.numberOfLoops = details.flag("loop") ? -1 : 0
        player.volume = 0
        player.play()
        apply(2)
        if let minutes = details.number("minutes"), minutes > 0 { end(after: minutes * 60) }
        done(.success(["seconds": player.duration]))
    }

    /// Fades out over the last half minute, so the quiet doesn't wake anyone.
    private func end(after seconds: TimeInterval) {
        let fade = min(30, seconds / 4)
        ending = Timer.scheduledTimer(withTimeInterval: seconds - fade, repeats: false) { [weak self] _ in
            guard let self = self, let player = self.loop else { return }
            player.setVolume(0, fadeDuration: fade)
            self.ending = Timer.scheduledTimer(withTimeInterval: fade, repeats: false) { [weak self] _ in
                self?.stop()
                self?.onDone?()
            }
        }
    }

    func stop() {
        ending?.invalidate()
        ending = nil
        guard let old = loop else { return }
        loop = nil
        old.setVolume(0, fadeDuration: 0.4)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { old.stop() }
    }

    func set(volume new: Double?, limit newLimit: Double?) {
        if let new = new { volume = Float(min(max(new, 0), 1)) }
        if let newLimit = newLimit { limit = Float(min(max(newLimit, 0.05), 1)) }
        apply(0.2)
    }

    /// Turns the rain down while someone talks or an alarm rings.
    func quieter(_ on: Bool) {
        guard isQuieter != on else { return }
        isQuieter = on
        apply(0.3)
    }

    /// After a phone call or another interruption.
    func carryOn() { if let loop = loop, !loop.isPlaying { Session.play(); loop.play() } }
}

/// The phone's own volume. Used only so that an alarm can be heard when the phone was turned all the way down.
final class PhoneVolume {
    /// The volume control has to be on a screen to work. It's only there while it's needed.
    weak var host: UIView?
    private let view = MPVolumeView(frame: CGRect(x: -300, y: -300, width: 10, height: 10))
    private var before: Float?

    private var slider: UISlider? { view.subviews.compactMap { $0 as? UISlider }.first }

    func raise(to least: Float) {
        let now = AVAudioSession.sharedInstance().outputVolume
        guard now < least, before == nil else { return }
        before = now
        host?.addSubview(view)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            if self?.before != nil { self?.slider?.value = least }
        }
    }

    func putBack() {
        guard let old = before else { return }
        before = nil
        slider?.value = old
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            if self?.before == nil { self?.view.removeFromSuperview() }
        }
    }
}
