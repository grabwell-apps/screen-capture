import AppKit
import CaptureCore
import Vision

/// Reads the text (and QR codes, barcodes) in a picture with the Mac's own text recognition. Runs on this Mac,
/// with no network.
enum TextRecognizer {
    struct Result { var lines: [RecognizedLine]; var codes: [String] }

    static func recognize(_ image: CGImage, languages: [String], readCodes: Bool, customWords: [String] = []) throws -> Result {
        // Very small areas (a single word, a short label) read better enlarged.
        let enlarge: Double = image.height < 120 ? 3 : 1
        let input = enlarge > 1 ? image.scaled(by: enlarge) : image
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let words = customWords.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !words.isEmpty { request.customWords = words }
        if languages.isEmpty {
            request.automaticallyDetectsLanguage = true
        } else {
            request.recognitionLanguages = languages
        }
        var requests: [VNRequest] = [request]
        let codes = VNDetectBarcodesRequest()
        if readCodes { requests.append(codes) }
        try VNImageRequestHandler(cgImage: input, options: [:]).perform(requests)

        // Places are given in the picture's own pixels.
        let w = Double(input.width) / enlarge, h = Double(input.height) / enlarge
        let lines = (request.results ?? []).compactMap { o -> RecognizedLine? in
            guard let text = o.topCandidates(1).first?.string else { return nil }
            let b = o.boundingBox
            return RecognizedLine(text: text, x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h)
        }
        var payloads: [String] = []
        if readCodes {
            for p in (codes.results ?? []).compactMap(\.payloadStringValue) where !payloads.contains(p) { payloads.append(p) }
        }
        return Result(lines: lines, codes: payloads)
    }

    /// The text to copy: the words in reading order, then any code contents. A picture that is only a code gives
    /// just the code's contents (a link, for example).
    static func text(_ r: Result, keepLineBreaks: Bool) -> String {
        text(r, mode: keepLineBreaks ? .keep : .paragraphs)
    }

    static func text(_ r: Result, mode: TextLines) -> String {
        let words = TextOutput.text(r.lines, mode: mode)
        if r.codes.isEmpty { return words }
        if words.isEmpty || r.lines.count <= 1 && r.codes.count == 1 { return r.codes.joined(separator: "\n") }
        return words + "\n\n" + r.codes.joined(separator: "\n")
    }
}

/// Grab Text: the chosen area → text on the clipboard, with a card saying what was copied, or clearly saying that
/// nothing was found (and leaving the clipboard as it was).
final class TextGrab {
    let model: AppModel
    private let queue = DispatchQueue(label: "ocr", qos: .userInitiated)
    init(model: AppModel) { self.model = model }
    /// Every successful grab (for the history).
    var onText: ((String, CGImage) -> Void)?

    /// Text recognition prepares its models the first time it's used on a Mac (measured: 39 s once, then 0.2 s in
    /// a new process and 0.05 s after that). Doing a tiny read in the background soon after launch means the user's
    /// first Grab Text doesn't wait for it.
    func warmUp() {
        queue.asyncAfter(deadline: .now() + 3) {
            let blank = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()
            if let blank { _ = try? TextRecognizer.recognize(blank, languages: [], readCodes: false) }
        }
    }

    /// Grab Text from a picture file (or a PDF's first page).
    func handle(file url: URL, done: ((String?) -> Void)? = nil) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            System.play(.failed)
            Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't open that picture"),
                                    detail: url.lastPathComponent, isError: true), seconds: 6)
            return done?(nil) ?? ()
        }
        handle(img, done: done)
    }

    func handle(_ image: CGImage, done: ((String?) -> Void)? = nil) {
        let s = model.settings
        var finished = false
        // If reading takes a moment, say so, so it never looks as if nothing happened.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if !finished { Toast.show(ToastContent(symbol: "hourglass", title: L("Reading text…"), detail: ""), seconds: 120) }
        }
        queue.async {
            let result = Result { try TextRecognizer.recognize(image, languages: s.textLanguages, readCodes: s.textReadCodes,
                                                                customWords: s.textCustomWords) }
            DispatchQueue.main.async {
                finished = true
                if Toast.lastShown?.title == L("Reading text…") { Toast.hide() }
                switch result {
                case .failure(let e):
                    System.play(.failed)
                    Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't read the text"),
                                            detail: e.localizedDescription, isError: true), seconds: 8)
                    done?(nil)
                case .success(let r):
                    let read = TextRecognizer.text(r, mode: s.textLines)
                    guard !read.isEmpty else {
                        System.play(.failed)
                        Toast.show(ToastContent(symbol: "text.viewfinder", title: L("No text found"),
                                                detail: L("Nothing readable in that area, so the clipboard wasn't changed. Try a larger area or zoom in first."),
                                                isError: true), seconds: 6)
                        return done?(nil) ?? ()
                    }
                    let text = s.textCopyFormat == .json ? TextOutput.json(r.lines, codes: r.codes, scale: 1)
                        : TextOutput.applying(template: s.textTemplate, to: read)
                    guard Clipboard.copyText(text) else {
                        System.play(.failed)
                        Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't copy the text"),
                                                detail: L("The clipboard didn't accept it. Try again."), isError: true), seconds: 8)
                        return done?(nil) ?? ()
                    }
                    // A link in a QR code can open at once.
                    let codeLinks = r.codes.flatMap { TextOutput.links(in: $0) }
                    if s.textOpenCodeLinks, let link = codeLinks.first { System.open(link) }
                    if s.textShowPreview {
                        let lineCount = read.split(separator: "\n", omittingEmptySubsequences: true).count
                        let title = r.lines.isEmpty ? L("Copied the code's contents")
                            : String(format: lineCount == 1 ? L("Copied %d line of text") : L("Copied %d lines of text"), lineCount)
                        Toast.show(ToastContent(symbol: "doc.on.clipboard", title: title, detail: String(text.prefix(300)),
                                                actions: Self.actions(read: read, result: r, settings: s, openedLink: s.textOpenCodeLinks && !codeLinks.isEmpty)),
                                   seconds: s.previewSeconds)
                    }
                    self.onText?(read, image)
                    done?(text)
                }
            }
        }
    }

    /// The notice's buttons: switch the line layout, send the text to the chosen web page, open the first link.
    static func actions(read: String, result r: TextRecognizer.Result, settings s: Settings, openedLink: Bool) -> [(String, () -> Void)] {
        var out: [(String, () -> Void)] = []
        if r.lines.count >= 2 {
            if s.textLines == .keep {
                out.append((L("Join Lines"), { Clipboard.copyText(TextOutput.text(r.lines, mode: .paragraphs)) }))
            } else {
                out.append((L("Keep Line Breaks"), { Clipboard.copyText(TextOutput.text(r.lines, mode: .keep)) }))
            }
        }
        if let link = TextOutput.links(in: read + "\n" + r.codes.joined(separator: "\n")).first, !openedLink {
            out.append((L("Open Link"), { System.open(link) }))
        }
        if let service = s.webServices.first(where: { $0.name == s.textServiceButton }), let url = service.address(for: read) {
            out.append((L(service.name), { System.open(url) }))
        }
        return out
    }
}
