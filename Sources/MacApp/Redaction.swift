import AppKit
import CaptureCore
import Vision

/// Finds what to hide in a picture by reading its text on this Mac: sensitive things (e-mail addresses, card
/// numbers, IP addresses, keys) and any words the user lists. Boxes are in the picture's points, top-left origin.
enum Redaction {
    struct Found {
        let kind: SensitiveText.Kind?
        let text: String
        let box: CGRect
        /// The height of the text line it's in (for the strength floor).
        let lineHeight: Double
    }

    static func find(in image: CGImage, scale: CGFloat, kinds: Set<SensitiveText.Kind>, words: [String] = []) throws -> [Found] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false   // keys and addresses aren't words
        request.minimumTextHeight = 0
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let W = CGFloat(image.width) / scale, H = CGFloat(image.height) / scale
        func points(_ bb: CGRect) -> CGRect {
            CGRect(x: bb.minX * W, y: (1 - bb.maxY) * H, width: bb.width * W, height: bb.height * H)
        }
        let wanted = words.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var out: [Found] = []
        for obs in request.results ?? [] {
            guard let cand = obs.topCandidates(1).first else { continue }
            let line = cand.string
            let lineBox = points(obs.boundingBox)
            var ranges: [(SensitiveText.Kind?, Range<String.Index>)] = SensitiveText.find(in: line, kinds: kinds).map { ($0.kind, $0.range) }
            for w in wanted {
                var from = line.startIndex
                while let r = line.range(of: w, options: [.caseInsensitive, .diacriticInsensitive], range: from..<line.endIndex) {
                    ranges.append((nil, r))
                    from = r.upperBound
                }
            }
            for (kind, r) in ranges {
                guard let bb = try? cand.boundingBox(for: r)?.boundingBox else { continue }
                // A little margin, and the full height of the line, so no stroke of a letter shows.
                var box = points(bb)
                box = CGRect(x: box.minX - 3, y: min(box.minY, lineBox.minY) - 2, width: box.width + 6,
                             height: max(box.maxY, lineBox.maxY) - min(box.minY, lineBox.minY) + 4)
                out.append(Found(kind: kind, text: String(line[r]), box: box.integral, lineHeight: Double(lineBox.height)))
            }
        }
        return out
    }

    /// The tallest text line inside a box (points), or 0 if there's no text there.
    static func tallestText(in image: CGImage, scale: CGFloat, box: CGRect) -> Double {
        let px = CGRect(x: box.minX * scale, y: box.minY * scale, width: box.width * scale, height: box.height * scale).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard px.width >= 4, px.height >= 4, let part = image.cropping(to: px) else { return 0 }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: part, options: [:]).perform([request])) != nil else { return 0 }
        let tallest = (request.results ?? []).map(\.boundingBox.height).max() ?? 0
        return Double(tallest * px.height / scale)
    }

    /// Marks covering everything found, in the chosen style, each strong enough for its line.
    static func marks(for found: [Found], style: AnnotationKind) -> [Annotation] {
        found.map { f in
            var a = Annotation(kind: style, points: [f.box.origin, CGPoint(x: f.box.maxX, y: f.box.maxY)])
            if style == .blur || style == .pixelate { a.floor = SensitiveText.strengthFloor(textHeight: f.lineHeight, kind: style) }
            return a
        }
    }

    /// A summary such as "2 e-mail addresses, 1 key".
    static func summary(_ found: [Found]) -> String {
        var counts: [String: Int] = [:]
        for f in found {
            let name: String
            switch f.kind {
            case .email?: name = L("e-mail address")
            case .card?: name = L("card number")
            case .ip?: name = L("IP address")
            case .key?: name = L("key or password")
            case nil: name = L("listed word")
            }
            counts[name, default: 0] += 1
        }
        return counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
    }
}
