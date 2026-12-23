import Foundation

/// What the app remembers on this phone.
enum Settings {
    #if SELFTEST
    static let defaultAddress = "http://127.0.0.1:8095"
    #else
    static let defaultAddress = "http://aibox.local:8095"
    #endif

    /// Stands for "let the Pi make the voice" in the saved choice.
    static let piVoice = "pi"

    /// Stands for the voice inside the app.
    static let ownVoice = "own"

    /// Stands for "always use the listening model inside the app".
    static let ownEar = "own"

    private static let store = UserDefaults.standard

    static var address: URL {
        get {
            store.string(forKey: "address").flatMap(address(from:)) ?? URL(string: defaultAddress)!
        }
        set { store.set(newValue.absoluteString, forKey: "address") }
    }

    /// `ownEar`, or nil to let Apple's recognition try first when it works offline.
    static var ear: String? {
        get { store.string(forKey: "ear") }
        set { store.set(newValue, forKey: "ear") }
    }

    /// An iPhone voice identifier, `ownVoice`, `piVoice`, or nil when nothing was chosen yet.
    static var voice: String? {
        get { store.string(forKey: "voice") }
        set { store.set(newValue, forKey: "voice") }
    }

    /// Accepts what a person would type, such as "aibox.local" or "192.168.1.20:8095".
    static func address(from text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "http://" + text }
        guard var parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty
        else { return nil }
        if parts.port == nil && scheme == "http" { parts.port = 8095 }
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }
}
