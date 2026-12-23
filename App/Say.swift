import Foundation

/// Something the person should be told, in plain words.
struct Say: Error {
    let words: String
    init(_ words: String) { self.words = words }
}

/// An answer to the page, or a reason why there is none.
typealias Answer = (Result<[String: Any], Say>) -> Void

/// Runs on the main thread, now or soon.
func onMain(_ work: @escaping () -> Void) {
    if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
}

extension Dictionary where Key == String, Value == Any {
    func text(_ key: String) -> String { self[key] as? String ?? "" }
    func number(_ key: String) -> Double? { (self[key] as? NSNumber)?.doubleValue }
    func flag(_ key: String) -> Bool { (self[key] as? NSNumber)?.boolValue ?? false }
}
