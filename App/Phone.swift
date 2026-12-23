import UIKit

/// Small things the phone can do: the screen's brightness, a buzz, and what state it's in.
final class Phone {
    private var usual: CGFloat?
    private var wanted: CGFloat?

    func setBrightness(_ value: Double) {
        if usual == nil { usual = UIScreen.main.brightness }
        wanted = CGFloat(min(max(value, 0), 1))
        UIScreen.main.brightness = wanted!
    }

    func restoreBrightness() {
        wanted = nil
        if let usual = usual { UIScreen.main.brightness = usual }
        usual = nil
    }

    /// Other apps shouldn't stay dark because Pibot was asleep.
    func leaving() { if let usual = usual { UIScreen.main.brightness = usual } }
    func comingBack() { if let wanted = wanted { UIScreen.main.brightness = wanted } }

    func buzz(_ kind: String) {
        switch kind {
        case "good": UINotificationFeedbackGenerator().notificationOccurred(.success)
        case "bad": UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case "firm": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case "soft": UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        default: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    static func state() -> [String: Any] {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let heat = ["cool", "warm", "hot", "very hot"]
        return [
            "battery": Int((UIDevice.current.batteryLevel * 100).rounded()),
            "charging": UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full,
            "heat": heat[min(ProcessInfo.processInfo.thermalState.rawValue, 3)]
        ]
    }

    /// What to hand to the share sheet: a text file, so it can be opened anywhere.
    static func fileToShare(_ details: [String: Any]) -> URL? {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var name = details.text("name").components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if name.isEmpty || name.hasPrefix(".") { name = "Pibot" }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(String(name.prefix(80)) + ".txt")
        guard let data = details.text("text").data(using: .utf8), (try? data.write(to: url)) != nil else { return nil }
        return url
    }
}
