import AudioToolbox
import AVFoundation
import UserNotifications

/// The phone's own copy of the timers and reminders. It rings by itself, even when the Pi is off.
final class Alarms: NSObject, UNUserNotificationCenterDelegate {
    struct Alarm: Codable, Equatable {
        var id: Int
        var label: String
        var kind: String
        var ref: Double // the time the Pi knows it by
        var due: Double
        var days: [Int]? // 0 is Monday
        var every: Int

        var key: String { "\(id):\(Int(ref))" }
        var repeats: Bool { every > 0 || !(days ?? []).isEmpty }
    }

    /// One that was answered on the phone, to tell the Pi about.
    struct Report: Codable {
        let id: Int
        let due: Double
        let at: Double
        let snooze: Bool
    }

    private struct Saved: Codable {
        var alarms: [Alarm] = []
        var reports: [Report] = []
        var answered: [String] = []
    }

    var onRing: (([Alarm]) -> Void)?
    var onQuiet: (() -> Void)?

    private var saved = Saved()
    private(set) var ringing: [Alarm] = []
    private var bell: AVAudioPlayer?
    private var shake: Timer?
    private var clock: Timer?
    private var rangAt = Date.distantPast
    private let volume: PhoneVolume
    private let file: URL
    private let usesNotifications: Bool

    init(volume: PhoneVolume, file: URL? = nil, notifications: Bool = true) {
        self.volume = volume
        usesNotifications = notifications
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.file = file ?? folder.appendingPathComponent("alarms.json")
        super.init()
        if let data = try? Data(contentsOf: self.file), let old = try? JSONDecoder().decode(Saved.self, from: data) { saved = old }
        if notifications { UNUserNotificationCenter.current().delegate = self }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.look() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    deinit { clock?.invalidate() }

    private func save() {
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: file, options: .atomic) }
    }

    var next: Alarm? {
        saved.alarms.filter { a in !ringing.contains { $0.key == a.key } }.min { $0.due < $1.due }
    }

    var all: [Alarm] { saved.alarms }

    // MARK: From the page

    func set(_ list: [[String: Any]], done: @escaping Answer) {
        let now = Date().timeIntervalSince1970
        var new: [Alarm] = []
        for item in list.prefix(200) {
            guard let id = item.number("id"), let due = item.number("due") else { continue }
            let a = Alarm(
                id: Int(id), label: String(item.text("label").prefix(120)), kind: item.text("kind"), ref: item.number("ref") ?? due, due: due,
                days: (item["days"] as? [NSNumber])?.map { $0.intValue }.filter { (0...6).contains($0) },
                every: max(0, Int(item.number("every") ?? 0)))
            if saved.answered.contains(a.key) { continue } // the Pi hasn't heard yet that this one was answered
            new.append(a)
            // The Pi says it's ringing, for example because it was late
            if item.flag("ringing"), !ringing.contains(where: { $0.key == a.key }) { ring([a]) }
            if due < now - 120, !item.flag("ringing") { new.removeLast() }
        }
        saved.alarms = new
        save()
        schedule { warning in done(.success(warning.map { ["warn": $0] } ?? [:])) }
    }

    func reports() -> [[String: Any]] {
        saved.reports.map { ["id": $0.id, "due": $0.due, "at": $0.at, "snooze": $0.snooze] }
    }

    func clear(_ count: Int) {
        saved.reports.removeFirst(min(max(count, 0), saved.reports.count))
        save()
    }

    // MARK: Ringing

    private func look() {
        let now = Date().timeIntervalSince1970
        let due = saved.alarms.filter { a in a.due <= now && !ringing.contains { $0.key == a.key } && !saved.answered.contains(a.key) }
        if !due.isEmpty { ring(due) }
        if !ringing.isEmpty, Date().timeIntervalSince(rangAt) > 600 { quiet() } // ten minutes is enough; the words stay
    }

    private func ring(_ new: [Alarm]) {
        ringing += new
        rangAt = Date()
        if usesNotifications {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: new.flatMap { a in Alarms.names(a) })
        }
        if bell == nil, let url = Bundle.main.url(forResource: "alarm", withExtension: "wav") {
            Session.play()
            volume.raise(to: 0.5)
            bell = try? AVAudioPlayer(contentsOf: url)
            bell?.numberOfLoops = -1
            bell?.volume = 0.35
            bell?.play()
            bell?.setVolume(1, fadeDuration: 15)
            let timer = Timer(timeInterval: 2.6, repeats: true) { _ in AudioServicesPlaySystemSound(kSystemSoundID_Vibrate) }
            RunLoop.main.add(timer, forMode: .common)
            shake = timer
        }
        onRing?(ringing)
    }

    private func quiet() {
        bell?.stop()
        bell = nil
        shake?.invalidate()
        shake = nil
        volume.putBack()
    }

    /// Someone answered. Repeating ones move to their next time by themselves.
    func stop(snooze minutes: Int) {
        guard !ringing.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        for a in ringing {
            if a.id >= 0 { // the phone's own "ten more minutes" copies have numbers below zero
                saved.reports.append(Report(id: a.id, due: a.ref, at: now, snooze: minutes > 0))
                saved.answered = Array((saved.answered + [a.key]).suffix(200))
            }
            saved.alarms.removeAll { $0.key == a.key }
            if minutes > 0 {
                saved.alarms.append(Alarm(id: -1 - abs(a.id), label: a.label, kind: a.kind, ref: now, due: now + Double(minutes) * 60, days: nil, every: 0))
            }
            if a.repeats, a.id >= 0, let due = Alarms.nextTime(a, after: now) {
                var again = a
                again.due = due
                again.ref = due
                saved.alarms.append(again)
            }
        }
        saved.reports = Array(saved.reports.suffix(100))
        ringing = []
        quiet()
        save()
        schedule { _ in }
        onQuiet?()
    }

    static func nextTime(_ a: Alarm, after now: Double) -> Double? {
        if a.every > 0 {
            let gap = Double(a.every)
            return a.due + gap * max(1, ((now - a.due) / gap).rounded(.down) + 1)
        }
        guard let days = a.days, !days.isEmpty else { return nil }
        let clock = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: a.due))
        let times: [Date] = days.compactMap { day in
            var when = clock
            when.weekday = (day + 1) % 7 + 1 // Apple counts from Sunday, which is 1
            return Calendar.current.nextDate(after: Date(timeIntervalSince1970: now + 1), matching: when, matchingPolicy: .nextTime)
        }
        return times.min()?.timeIntervalSince1970
    }

    // MARK: When Pibot isn't on the screen

    private static func names(_ a: Alarm) -> [String] {
        (0..<5).map { "\(a.key)/\($0)" } + (0..<7).map { "\(a.key)/d\($0)" }
    }

    /// Hands iOS a copy, which rings when the app is closed. iOS keeps at most 64.
    private func schedule(_ done: @escaping (_ warning: String?) -> Void) {
        guard usesNotifications else { return done(nil) }
        let center = UNUserNotificationCenter.current()
        let alarms = saved.alarms.sorted { $0.due < $1.due }
        guard !alarms.isEmpty else {
            center.removeAllPendingNotificationRequests()
            return done(nil)
        }
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            onMain {
                center.removeAllPendingNotificationRequests()
                guard ok else {
                    return done("Reminders ring while Pibot is open. To ring when it's closed too, allow it: Settings > Pibot > Notifications.")
                }
                var left = 60
                for request in alarms.flatMap(Alarms.requests) where left > 0 {
                    left -= 1
                    center.add(request)
                }
                done(nil)
            }
        }
    }

    static func requests(_ a: Alarm) -> [UNNotificationRequest] {
        let content = UNMutableNotificationContent()
        content.title = a.label.isEmpty ? "Pibot" : a.label
        content.body = a.kind == "timer" ? "Time's up." : "Pibot is reminding you."
        content.sound = UNNotificationSound(named: UNNotificationSoundName("alarm.wav"))
        func request(_ name: String, _ trigger: UNNotificationTrigger) -> UNNotificationRequest {
            UNNotificationRequest(identifier: "\(a.key)/\(name)", content: content, trigger: trigger)
        }
        if let days = a.days, !days.isEmpty {
            let clock = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: a.due))
            if Set(days).count == 7 { return [request("d0", UNCalendarNotificationTrigger(dateMatching: clock, repeats: true))] }
            return days.map { day in
                var when = clock
                when.weekday = (day + 1) % 7 + 1
                return request("d\(day)", UNCalendarNotificationTrigger(dateMatching: when, repeats: true))
            }
        }
        let wait = a.due - Date().timeIntervalSince1970
        guard wait > 0 else { return [] }
        if a.every >= 60 {
            return (0..<4).map { request("\($0)", UNTimeIntervalNotificationTrigger(timeInterval: wait + Double($0 * a.every), repeats: false)) }
        }
        // A sound lasts half a minute at most, so it comes back a few times.
        return (0..<4).map { request("\($0)", UNTimeIntervalNotificationTrigger(timeInterval: wait + Double($0) * 40, repeats: false)) }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([]) // Pibot is open, so it rings itself
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}
