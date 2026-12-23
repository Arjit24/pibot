import PDFKit
import UIKit
import UniformTypeIdentifiers
import Vision

/// Gets the words out of photos, PDFs and scans, on the phone itself.
enum TextReader {
    private static let work = DispatchQueue(label: "pibot.reader", qos: .userInitiated)

    // MARK: Pictures

    /// The words in a picture, line by line. `done` runs on the main thread.
    static func read(_ image: UIImage, done: @escaping (String) -> Void) {
        work.async {
            let text = words(in: image)
            onMain { done(text) }
        }
    }

    static func words(in image: UIImage) -> String {
        guard let picture = image.cgImage else { return "" }
        return words(in: picture, turned: CGImagePropertyOrientation(image.imageOrientation))
    }

    static func words(in picture: CGImage, turned: CGImagePropertyOrientation = .up) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["en-US"]
        try? VNImageRequestHandler(cgImage: picture, orientation: turned).perform([request])
        let lines: [Line] = (request.results ?? []).compactMap { seen in
            guard let best = seen.topCandidates(1).first, best.confidence > 0.25 else { return nil }
            let b = seen.boundingBox
            return Line(text: best.string, left: b.minX, right: b.maxX, top: 1 - b.maxY, bottom: 1 - b.minY)
        }
        return arrange(lines)
    }

    struct Line {
        let text: String
        let left, right, top, bottom: CGFloat
        var height: CGFloat { bottom - top }
        var middle: CGFloat { (top + bottom) / 2 }
    }

    /// Puts the lines in reading order: down each column, and across each row.
    static func arrange(_ lines: [Line]) -> String {
        guard !lines.isEmpty else { return "" }
        if let split = column(lines) {
            // What spans both columns above them, such as a title, comes first.
            let wide = lines.filter { $0.left < split - 0.04 && $0.right > split + 0.04 }
            let start = lines.filter { !($0.left < split - 0.04 && $0.right > split + 0.04) }.map { $0.top }.min() ?? 0
            let above = wide.filter { $0.middle < start }
            let rest = lines.filter { l in !above.contains { $0.top == l.top && $0.left == l.left } }
            let left = rest.filter { ($0.left + $0.right) / 2 < split }, right = rest.filter { ($0.left + $0.right) / 2 >= split }
            return [above, left, right].map(rows).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        return rows(lines)
    }

    /// Finds the empty strip between two columns of running text, if there is one.
    private static func column(_ lines: [Line]) -> CGFloat? {
        guard lines.count >= 12 else { return nil }
        for step in 0...12 {
            let x = 0.38 + CGFloat(step) * 0.02
            let across = lines.filter { $0.left < x - 0.01 && $0.right > x + 0.01 }.count
            let left = lines.filter { $0.right <= x + 0.01 }, right = lines.filter { $0.left >= x - 0.01 }
            guard across * 12 <= lines.count, left.count >= 5, right.count >= 5 else { continue }
            // Short bits on both sides are a table or a recipe, which is read across.
            let long = { (side: [Line]) in side.reduce(0) { $0 + $1.text.count } / side.count >= 20 }
            if long(left) && long(right) { return x }
        }
        return nil
    }

    private static func rows(_ lines: [Line]) -> String {
        var out = ""
        var row: [Line] = []
        var last: (bottom: CGFloat, height: CGFloat)?
        func end() {
            guard !row.isEmpty else { return }
            let top = row.map { $0.top }.min()!, bottom = row.map { $0.bottom }.max()!, height = row.map { $0.height }.max()!
            if let last = last { out += top - last.bottom > max(last.height, height) * 0.9 ? "\n\n" : "\n" }
            out += row.sorted { $0.left < $1.left }.map { $0.text }.joined(separator: " ")
            last = (bottom, height)
            row = []
        }
        for line in lines.sorted(by: { $0.middle < $1.middle }) {
            if let first = row.first, abs(line.middle - first.middle) > min(line.height, first.height) * 0.5 { end() }
            row.append(line)
        }
        end()
        return out
    }

    // MARK: Files

    /// Reads a file the person picked. PDFs and pictures become pages of text; the Pi can open the rest by itself.
    static func open(_ url: URL, progress: @escaping (_ page: Int, _ of: Int) -> Void, done: @escaping Answer) {
        let name = url.lastPathComponent
        work.async {
            let data = try? Data(contentsOf: url, options: .mappedIfSafe)
            let answer: Result<[String: Any], Say>
            if let data = data, data.count < 300_000_000 {
                answer = read(data, name: name, progress: { page, of in onMain { progress(page, of) } })
            } else {
                answer = .failure(Say(data == nil ? "I couldn't open that file." : "That file is too big for me."))
            }
            onMain { done(answer) }
        }
    }

    static func read(_ data: Data, name: String, progress: (Int, Int) -> Void) -> Result<[String: Any], Say> {
        if data.starts(with: Array("%PDF".utf8)) || name.lowercased().hasSuffix(".pdf") {
            return pdf(data, name: name, progress: progress)
        }
        if let image = UIImage(data: data) {
            let text = words(in: image)
            return text.isEmpty ? .failure(Say("I couldn't find any words in that picture.")) : .success(["name": name, "pages": [text]])
        }
        guard data.count < 55_000_000 else { return .failure(Say("That file is too big for me.")) }
        return .success(["name": name, "data": data.base64EncodedString()])
    }

    private static func pdf(_ data: Data, name: String, progress: (Int, Int) -> Void) -> Result<[String: Any], Say> {
        guard let file = PDFDocument(data: data) else { return .failure(Say("That PDF is damaged, so I couldn't open it.")) }
        guard !file.isLocked else { return .failure(Say("That PDF needs a password. Save a copy without one, then try again.")) }
        let count = min(file.pageCount, 2000)
        var pages: [String] = []
        for number in 0..<count {
            autoreleasepool {
                guard let page = file.page(at: number) else { return }
                let text = page.string ?? ""
                if text.filter({ $0.isLetter }).count >= 15 {
                    pages.append(text)
                } else { // a scan, or a picture
                    progress(number + 1, count)
                    pages.append(picture(of: page).map { words(in: $0) } ?? "")
                }
            }
        }
        guard pages.contains(where: { $0.contains { $0.isLetter } }) else { return .failure(Say("I couldn't find any words in that PDF.")) }
        return .success(["name": name, "pages": pages])
    }

    private static func picture(of page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .cropBox)
        let turned = page.rotation % 180 != 0
        let size = turned ? CGSize(width: box.height, height: box.width) : box.size
        guard size.width > 1, size.height > 1 else { return nil }
        let scale = min(4, 2200 / max(size.width, size.height))
        return page.thumbnail(of: CGSize(width: size.width * scale, height: size.height * scale), for: .cropBox).cgImage
    }

    static let types: [UTType] = [
        .pdf, .epub, .plainText, .html, .image, UTType("org.openxmlformats.wordprocessingml.document"), UTType("net.daringfireball.markdown")
    ].compactMap { $0 }
}

extension CGImagePropertyOrientation {
    init(_ image: UIImage.Orientation) {
        switch image {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
