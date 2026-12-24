#if SELFTEST
import AVFoundation
import PDFKit
import UIKit

/// Runs only in test builds, in a simulator on GitHub. Checks the parts that need a real iOS.
enum SelfTest {
    private static var failed = 0

    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if !ok { failed += 1 }
        log("\(ok ? "ok  " : "FAIL") \(name)\(ok && detail.count > 200 ? "" : " \(detail)")")
    }

    static func log(_ text: String) {
        print("TEST \(text)")
        fflush(stdout)
    }

    static func run(in window: UIWindow) {
        setvbuf(stdout, nil, _IONBF, 0)
        Settings.voice = Settings.ownVoice
        words()
        alarms {
            speech {
                sounds {
                    log("memory \(memory()) MB")
                    log("waiting for the page")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 45) { finish("the page didn't finish") }
                }
            }
        }
    }

    static func finish(_ problem: String?) {
        if let problem = problem { check("page", false, problem) }
        log(failed == 0 ? "ALL OK" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }

    static func memory() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    // MARK: Reading

    private static func page(_ draw: @escaping (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 1240, height: 1754), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1240, height: 1754))
            draw(context.cgContext)
        }
    }

    private static func put(_ text: String, _ box: CGRect, _ size: CGFloat = 34) {
        (text as NSString).draw(in: box, withAttributes: [.font: UIFont(name: "Georgia", size: size) ?? .systemFont(ofSize: size), .foregroundColor: UIColor.black])
    }

    private static let letter = "Dear Sam,\n\nThank you for your letter about the garden. The roses are doing very well this year, and the new bench has arrived.\n\nWith love,\nAunt Meera"

    private static func words() {
        let picture = page { _ in put(letter, CGRect(x: 120, y: 160, width: 1000, height: 900), 40) }
        let text = TextReader.words(in: picture)
        check("reads a letter", text.replacingOccurrences(of: "\n", with: " ").contains("The roses are doing") && text.contains("Aunt Meera") && text.contains("\n\n"), text.debugDescription)

        let left = "The first column talks about the sea and the boats that go out early every morning before the sun is up. "
        let right = "The second column talks about bread and how it is baked slowly in an old oven behind the house. "
        let columns = page { _ in
            put("A title across the page", CGRect(x: 120, y: 80, width: 1000, height: 80), 54)
            put(String(repeating: left, count: 3), CGRect(x: 100, y: 220, width: 480, height: 1300))
            put(String(repeating: right, count: 3), CGRect(x: 670, y: 220, width: 480, height: 1300))
        }
        let both = TextReader.words(in: columns)
        let a = both.range(of: "boats", options: .backwards)?.lowerBound, b = both.range(of: "bread")?.lowerBound
        check("two columns", both.hasPrefix("A title") && a != nil && b != nil && a! < b!, String(both.prefix(160)).debugDescription)

        let recipe = page { _ in
            put("Pancakes", CGRect(x: 120, y: 80, width: 900, height: 80), 54)
            for (i, row) in [("Flour", "200 g"), ("Eggs", "2"), ("Milk", "300 ml"), ("Butter", "50 g"), ("Salt", "1 pinch"), ("Sugar", "2 tbsp")].enumerated() {
                put(row.0, CGRect(x: 120, y: 240 + i * 80, width: 300, height: 60))
                put(row.1, CGRect(x: 760, y: 240 + i * 80, width: 300, height: 60))
            }
        }
        let rows = TextReader.words(in: recipe)
        check("table rows", rows.contains("Flour 200 g") && rows.contains("Milk 300 ml"), rows.debugDescription)

        let box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let pdf = UIGraphicsPDFRenderer(bounds: box).pdfData { context in
            context.beginPage()
            put(letter, CGRect(x: 60, y: 60, width: 480, height: 600), 16)
            context.beginPage()
            picture.draw(in: box)
        }
        var scans = 0
        switch TextReader.read(pdf, name: "Letter.pdf", progress: { _, _ in scans += 1 }) {
        case .success(let got):
            let pages = got["pages"] as? [String] ?? []
            check("PDF with text", pages.first?.contains("The roses are doing") == true, (pages.first ?? "").debugDescription)
            check("scanned PDF", pages.count == 2 && pages[1].replacingOccurrences(of: "\n", with: " ").contains("The roses are doing") && scans == 1, (pages.last ?? "").debugDescription)
        case .failure(let say): check("PDF", false, say.words)
        }
        if case .failure(let say) = TextReader.read(Data("%PDF-1.4 junk".utf8), name: "x.pdf", progress: { _, _ in }) { check("bad PDF", true, say.words) } else { check("bad PDF", false) }
        if case .success(let got) = TextReader.read(Data("PK stuff".utf8), name: "a.epub", progress: { _, _ in }) { check("other files go to the Pi", got["data"] != nil) } else { check("other files", false) }
    }

    // MARK: Alarms

    private static var keep: [Any] = []

    private static func alarms(_ next: @escaping () -> Void) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("test-alarms-\(UUID().uuidString).json")
        let alarms = Alarms(volume: PhoneVolume(), file: file, notifications: false)
        keep.append(alarms)
        let now = Date().timeIntervalSince1970
        var rang = 0
        alarms.onRing = { list in
            rang += 1
            check("alarm rings by itself", list.map { $0.label } == ["Tea"], "\(Date().timeIntervalSince1970 - now) s")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                alarms.stop(snooze: 10)
                let report = alarms.reports().first
                check("answer is kept for the Pi", report?["id"] as? Int == 7 && report?["snooze"] as? Bool == true, "\(report ?? [:])")
                check("ten more minutes", alarms.all.contains { $0.id < 0 && abs($0.due - now - 602) < 4 } && alarms.ringing.isEmpty)
                alarms.set([["id": 7, "label": "Tea", "kind": "timer", "ref": now + 1.5, "due": now + 1.5]]) { _ in }
                check("an answered alarm doesn't come back", alarms.all.isEmpty)
                let again = Alarms(volume: PhoneVolume(), file: file, notifications: false)
                check("kept after closing the app", again.reports().count == 1)
                alarms.clear(1)
                check("cleared", alarms.reports().isEmpty)
                next()
            }
        }
        alarms.set([["id": 7, "label": "Tea", "kind": "timer", "ref": now + 1.5, "due": now + 1.5]]) { _ in }

        var parts = DateComponents(year: 2026, month: 12, day: 23, hour: 8, minute: 0) // a Wednesday
        let wednesday = Calendar.current.date(from: parts)!.timeIntervalSince1970
        func time(_ days: [Int]?, _ every: Int, _ after: Double) -> Double? {
            Alarms.nextTime(Alarms.Alarm(id: 1, label: "", kind: "", ref: 0, due: wednesday, days: days, every: every), after: after)
        }
        parts.day = 24
        check("every day", time([0, 1, 2, 3, 4, 5, 6], 0, wednesday + 60) == Calendar.current.date(from: parts)!.timeIntervalSince1970)
        parts.day = 28
        check("only Mondays", time([0], 0, wednesday + 60) == Calendar.current.date(from: parts)!.timeIntervalSince1970)
        check("every two hours", time(nil, 7200, wednesday + 7300) == wednesday + 14400)
        let weekday = Alarms.Alarm(id: 1, label: "Up", kind: "reminder", ref: 0, due: wednesday, days: [0, 1, 2, 3, 4], every: 0)
        let days = Alarms.requests(weekday).compactMap { ($0.trigger as? UNCalendarNotificationTrigger)?.dateComponents.weekday }.sorted()
        check("weekday copies for iOS", days == [2, 3, 4, 5, 6], "\(days)")
        check("one-time copies for iOS", Alarms.requests(Alarms.Alarm(id: 2, label: "", kind: "timer", ref: 0, due: now + 100, days: nil, every: 0)).count == 4)
    }

    // MARK: Speaking and hearing

    private static func speech(_ next: @escaping () -> Void) {
        check("speech models are inside", OfflineSpeech.hasEar && OfflineSpeech.hasVoice)
        let begun = Date()
        OfflineSpeech.say("Remind me every day at eight to take my pills.", speed: 1) { wav in
            check("makes a voice", (wav?.count ?? 0) > 40000, "\(wav?.count ?? 0) bytes in \(Date().timeIntervalSince(begun)) s")
            guard let wav = wav, let samples = plain(wav) else { return next() }
            check("voice counts as talking", Listener.hasVoice(samples) && !Listener.hasVoice([Float](repeating: 0.0005, count: 16000)))
            let hearing = Date()
            OfflineSpeech.hear(samples) { text in
                check("hears it", text.lowercased().contains("take my pills"), "\(text.debugDescription) in \(Date().timeIntervalSince(hearing)) s")
                check("splits sentences", NaturalVoice.sentences("Hello there. Dr. Smith is here! \u{2022} 2 eggs").count >= 3, "\(NaturalVoice.sentences("Hello there. Dr. Smith is here! \u{2022} 2 eggs"))")
                next()
            }
        }
    }

    private static func plain(_ wav: Data) -> [Float]? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test.wav")
        try? wav.write(to: url)
        guard let file = try? AVAudioFile(forReading: url), let to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let from = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)), (try? file.read(into: from)) != nil,
              let converter = AVAudioConverter(from: file.processingFormat, to: to),
              let out = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(file.length) * 16000 / file.processingFormat.sampleRate) + 100)
        else { return nil }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = given ? .endOfStream : .haveData
            defer { given = true }
            return given ? nil : from
        }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }

    // MARK: Sounds

    private static func sounds(_ next: @escaping () -> Void) {
        check("limit holds", SoundPlayer.allowed(0.5, limit: 0.3, phone: 1) < 0.1 && SoundPlayer.allowed(0.5, limit: 0.6, phone: 0.4) == 0.5)
        let player = SoundPlayer()
        keep.append(player)
        let tone = (0..<16000).map { Float(sin(Double($0) * 0.1)) * 0.3 }
        let wav = tone.withUnsafeBufferPointer { OfflineSpeech.wav($0, rate: 16000) }!
        player.play(["data": wav.base64EncodedString(), "loop": true, "volume": 0.2, "limit": 0.6, "minutes": 0.05], from: URL(string: "http://x")!) { result in
            if case .success = result { check("plays a sound", true) } else { check("plays a sound", false, "\(result)") }
        }
        player.play(["url": "http://example.com/a.wav"], from: Settings.address) { result in
            if case .failure = result { check("sounds only from the Pi", true) } else { check("sounds only from the Pi", false) }
        }
        let begun = Date()
        player.onDone = {
            check("sleep timer", abs(Date().timeIntervalSince(begun) - 3) < 1.2, "\(Date().timeIntervalSince(begun)) s")
            check("shares a file", Phone.fileToShare(["name": "Grandma's: bread/1", "text": "Flour"]).flatMap { try? String(contentsOf: $0, encoding: .utf8) } == "Flour")
            next()
        }
    }
}
#endif
