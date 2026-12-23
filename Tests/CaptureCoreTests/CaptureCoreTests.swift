import CaptureCore
import XCTest

final class FileNamingTests: XCTestCase {
    func testTokens() {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 20; c.hour = 9; c.minute = 5; c.second = 7
        let date = Calendar(identifier: .gregorian).date(from: c)!
        XCTAssertEqual(FileNaming.name(pattern: "Screenshot {date} at {time}", date: date), "Screenshot 2026-12-20 at 09.05.07")
        XCTAssertEqual(FileNaming.name(pattern: "{app}-{counter}-{random}", date: date, app: "Safari", counter: 3, random: { "abc" }),
                       "Safari-3-abc")
        XCTAssertEqual(FileNaming.name(pattern: "{year}{month}{day}_{hour}{minute}{second}", date: date), "20261220_090507")
    }

    func testSanitized() {
        XCTAssertEqual(FileNaming.sanitized("a/b:c"), "a-b-c")
        XCTAssertEqual(FileNaming.sanitized("..hidden"), "hidden")
        XCTAssertEqual(FileNaming.sanitized("   "), "Capture")
        XCTAssertEqual(FileNaming.sanitized(String(repeating: "x", count: 300)).count, 200)
    }

    func testUnique() {
        let folder = URL(fileURLWithPath: "/tmp/x")
        let taken: Set<String> = ["/tmp/x/S.png", "/tmp/x/S 2.png"]
        XCTAssertEqual(FileNaming.uniqueURL(folder: folder, name: "S", ext: "png", exists: { taken.contains($0.path) }).lastPathComponent, "S 3.png")
    }
}

final class SettingsTests: XCTestCase {
    func testDefaults() {
        let s = Settings()
        XCTAssertTrue(s.copyScreenshot && s.saveScreenshot)
        XCTAssertEqual(s.clipboardContent, .image)
        XCTAssertEqual(s.shortcut(.grabText)?.display, "⌃⇧2")
        XCTAssertEqual(s.shortcut(.record)?.display, "⌃⇧5")
        XCTAssertNil(s.shortcut(.captureLastRegion))
        XCTAssertEqual(s.encoding, RecordingPreset.standard.encoding)
    }

    func testDecodeKeepsDefaultsForMissingAndBadKeys() {
        let json = #"{"previewSeconds": 9, "imageFormat": "bogus", "unknownKey": 1, "lastArea": [1,2,3,4]}"#
        let s = Settings.decode(Data(json.utf8))
        XCTAssertEqual(s.previewSeconds, 9)
        XCTAssertEqual(s.imageFormat, .png)
        XCTAssertEqual(s.lastArea, [1, 2, 3, 4])
        XCTAssertEqual(Settings.decode(nil), Settings())
        XCTAssertEqual(Settings.decode(Data("garbage".utf8)), Settings())
    }

    func testRoundTrip() {
        var s = Settings()
        s.recordingPreset = .custom
        s.customFPS = 15
        s.textLanguages = ["fr-FR"]
        XCTAssertEqual(Settings.decode(s.encoded()), s)
        XCTAssertEqual(s.encoding.fps, 15)
    }
}

final class EncodingTests: XCTestCase {
    func testOutputSize() {
        let standard = RecordingPreset.standard.encoding!, sharp = RecordingPreset.sharp.encoding!
        XCTAssertTrue(standard.outputSize(points: CGSize(width: 1512, height: 982), scale: 2) == (1512, 982))
        XCTAssertTrue(sharp.outputSize(points: CGSize(width: 1512, height: 982), scale: 2) == (3024, 1964))
        XCTAssertTrue(standard.outputSize(points: CGSize(width: 101, height: 51), scale: 2) == (100, 50))
        XCTAssertTrue(standard.outputSize(points: CGSize(width: 1, height: 1), scale: 1) == (2, 2))
    }

    func testClamping() {
        let e = Encoding(codec: .hevc, quality: 2, fps: 500, retina: false)
        XCTAssertEqual(e.quality, 1)
        XCTAssertEqual(e.fps, 60)
    }

    func testEstimatesFollowMeasurements() {
        // Measured 20 Dec 2026: point size q0.65 30 fps ≈ 7.1 MB/min, Retina ≈ 17.6 MB/min.
        XCTAssertEqual(RecordingPreset.standard.encoding!.estimatedMBPerMinute(), 7.1, accuracy: 0.5)
        XCTAssertEqual(RecordingPreset.sharp.encoding!.estimatedMBPerMinute(), 17.6, accuracy: 1.5)
        XCTAssertLessThan(RecordingPreset.smallest.encoding!.estimatedMBPerMinute(), 7)
    }

    func testFormatting() {
        XCTAssertEqual(formatDuration(7), "0:07")
        XCTAssertEqual(formatDuration(754), "12:34")
        XCTAssertEqual(formatDuration(3723), "1:02:03")
    }
}

final class TextLayoutTests: XCTestCase {
    func line(_ t: String, _ x: Double, _ y: Double, w: Double = 100, h: Double = 20) -> RecognizedLine {
        RecognizedLine(text: t, x: x, y: y, width: w, height: h)
    }

    func testReadingOrderAndParagraphs() {
        let lines = [line("second", 0, 25), line("first", 0, 0), line("new paragraph", 0, 80)]
        XCTAssertEqual(TextLayout.text(from: lines, keepLineBreaks: true), "first\nsecond\n\nnew paragraph")
    }

    func testSameRowPiecesAndColumns() {
        let lines = [line("right", 400, 1), line("left", 0, 0), line("next", 110, 0, w: 40)]
        XCTAssertEqual(TextLayout.text(from: lines, keepLineBreaks: true), "left next\tright")
    }

    func testUnwrapAndHyphens() {
        let lines = [line("an exam-", 0, 0), line("ple of e-", 0, 25), line("Mail text", 0, 50)]
        XCTAssertEqual(TextLayout.text(from: lines, keepLineBreaks: false), "an example of e- Mail text")
    }

    func testEmpty() {
        XCTAssertEqual(TextLayout.text(from: [], keepLineBreaks: true), "")
        XCTAssertEqual(TextLayout.text(from: [line("  ", 0, 0)], keepLineBreaks: true), "")
    }
}

final class GeometryTests: XCTestCase {
    func testPixelCropFlipsAndScales() {
        let r = Geometry.pixelCrop(CGRect(x: 10, y: 20, width: 100, height: 50), viewSize: CGSize(width: 1000, height: 500),
                                   imageSize: CGSize(width: 2000, height: 1000))
        XCTAssertEqual(r, CGRect(x: 20, y: 860, width: 200, height: 100))
    }

    func testPixelCropStaysInside() {
        let r = Geometry.pixelCrop(CGRect(x: -10, y: -10, width: 50, height: 50), viewSize: CGSize(width: 100, height: 100),
                                   imageSize: CGSize(width: 100, height: 100))
        XCTAssertEqual(r, CGRect(x: 0, y: 60, width: 40, height: 40))
    }

    func testTopLeftAndAppKit() {
        XCTAssertEqual(Geometry.topLeft(CGRect(x: 5, y: 10, width: 20, height: 30), viewHeight: 100), CGRect(x: 5, y: 60, width: 20, height: 30))
        XCTAssertEqual(Geometry.appKitFrame(fromCG: CGRect(x: 0, y: 0, width: 100, height: 50), mainScreenHeight: 900),
                       CGRect(x: 0, y: 850, width: 100, height: 50))
        XCTAssertEqual(Geometry.rect(from: CGPoint(x: 50, y: 50), to: CGPoint(x: 10, y: 80), in: CGRect(x: 0, y: 0, width: 60, height: 60)),
                       CGRect(x: 10, y: 50, width: 40, height: 10))
    }
}

final class StitcherTests: XCTestCase {
    /// A page of distinct rows; a "frame" is a window of `height` rows starting at `top`, with optional fixed bands.
    func frame(_ top: Int, height: Int = 100, header: Int = 0, footer: Int = 0) -> [UInt64] {
        let body = (top..<(top + height - header - footer)).map { UInt64(1000 + $0) }
        return Array(repeating: 1, count: header).enumerated().map { UInt64(10 + $0.offset) } + body
            + Array(repeating: 2, count: footer).enumerated().map { UInt64(20 + $0.offset) }
    }

    func testScrollsDownAndJoins() {
        var s = Stitcher()
        XCTAssertEqual(s.add(frame(0)), .first)
        XCTAssertEqual(s.add(frame(30)), .added(30))
        XCTAssertEqual(s.add(frame(30)), .unchanged)
        XCTAssertEqual(s.add(frame(95)), .added(65))
        XCTAssertEqual(s.rows, (0..<195).map { UInt64(1000 + $0) })
        XCTAssertEqual(s.sources.count, 195)
        XCTAssertEqual(s.sources.last!.frame, 3)
    }

    func testFixedHeaderAndFooterKeptOnce() {
        var s = Stitcher()
        s.add(frame(0, header: 10, footer: 5))
        s.add(frame(40, header: 10, footer: 5))
        s.add(frame(80, header: 10, footer: 5))
        // 10 header rows, body rows 0..<165, 5 footer rows.
        XCTAssertEqual(s.rows.count, 10 + 165 + 5)
        XCTAssertEqual(Array(s.rows.prefix(10)), (0..<10).map { UInt64(10 + $0) })
        XCTAssertEqual(Array(s.rows.suffix(5)), (0..<5).map { UInt64(20 + $0) })
        XCTAssertEqual(s.rows[10], 1000)
        XCTAssertEqual(s.rows[10 + 164], 1164)
    }

    func testJumpTooFarIsNoMatch() {
        var s = Stitcher()
        s.add(frame(0))
        XCTAssertEqual(s.add(frame(500)), .noMatch)
        XCTAssertEqual(s.rows.count, 100)
    }

    func testPlainAreaDoesNotSlide() {
        XCTAssertNil(Stitcher.bestShift(previous: Array(repeating: 5, count: 50) + [1, 2, 3],
                                        next: Array(repeating: 5, count: 53), minimumOverlap: 10))
    }
}

final class HistoryTests: XCTestCase {
    func testSearchAndFilters() {
        var h = HistoryStore()
        h.add(HistoryItem(kind: .screenshot, date: Date(timeIntervalSince1970: 100), file: "/x/Screenshot 1.png", text: "Invoice total Café", app: "Safari"))
        h.add(HistoryItem(kind: .text, date: Date(timeIntervalSince1970: 200), text: "hello world"))
        h.add(HistoryItem(kind: .recording, date: Date(timeIntervalSince1970: 300), file: "/x/Rec.mp4", bytes: 10, seconds: 60, favourite: true))
        XCTAssertEqual(h.items.map(\.kind), [.recording, .text, .screenshot])
        XCTAssertEqual(h.search("cafe invoice").count, 1)
        XCTAssertEqual(h.search("SAFARI").count, 1)
        XCTAssertEqual(h.search("", filter: .text).count, 1)
        XCTAssertEqual(h.search("", filter: .favourites).first?.kind, .recording)
        XCTAssertEqual(h.search("world hello").first?.title, "hello world")
        XCTAssertEqual(h.stats.recordings, 1)
        XCTAssertEqual(h.stats.recordedSeconds, 60)
    }

    func testRoundTripAndExpiry() {
        var h = HistoryStore()
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        for d in 0..<5 { h.add(HistoryItem(kind: .text, date: now.addingTimeInterval(-Double(d) * 86_400), text: "\(d)")) }
        h.update(h.items[4].id) { $0.favourite = true }
        XCTAssertEqual(HistoryStore.decode(h.encoded()).items, h.items)
        XCTAssertEqual(h.expired(now: now, keepDays: 2, maxItems: 0).map(\.text), ["3"])   // 4 is a favourite
        XCTAssertEqual(h.expired(now: now, keepDays: 0, maxItems: 2).map(\.text), ["2", "3"])
        XCTAssertEqual(h.remove([h.items[0].id]).count, 1)
        XCTAssertEqual(h.items.count, 4)
    }
}

final class AnnotationTests: XCTestCase {
    func testCounterLabels() {
        XCTAssertEqual(CounterStyle.numbers.label(12), "12")
        XCTAssertEqual(CounterStyle.upperLetters.label(1), "A")
        XCTAssertEqual(CounterStyle.upperLetters.label(26), "Z")
        XCTAssertEqual(CounterStyle.upperLetters.label(27), "AA")
        XCTAssertEqual(CounterStyle.lowerLetters.label(3), "c")
        XCTAssertEqual(CounterStyle.upperRoman.label(1994), "MCMXCIV")
        XCTAssertEqual(CounterStyle.lowerRoman.label(4), "iv")
        XCTAssertEqual(CounterStyle.upperRoman.label(0), "0")
    }

    func testHitTesting() {
        let line = Annotation(kind: .line, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)])
        XCTAssertTrue(line.contains(CGPoint(x: 50, y: 5)))
        XCTAssertFalse(line.contains(CGPoint(x: 50, y: 20)))
        let big = Annotation(kind: .ellipse, points: [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 100)])
        XCTAssertTrue(big.contains(CGPoint(x: 100, y: 1)), "on the outline")
        XCTAssertFalse(big.contains(CGPoint(x: 100, y: 50)), "middle of a large outline oval doesn't pick it")
        var filled = big; filled.filled = true
        XCTAssertTrue(filled.contains(CGPoint(x: 100, y: 50)))
        var doc = EditorDocument(size: CGSize(width: 300, height: 200), scale: 2)
        doc.annotations = [Annotation(kind: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 90)]), line]
        XCTAssertEqual(doc.hit(CGPoint(x: 50, y: 2))?.kind, .line, "the topmost mark wins")
    }

    func testHandlesAndConstraints() {
        let r = Annotation(kind: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 30)])
        XCTAssertEqual(r.handles.count, 8)
        XCTAssertEqual(r.dragging(handle: 4, to: CGPoint(x: 70, y: 60)).box, CGRect(x: 10, y: 10, width: 60, height: 50))
        XCTAssertEqual(r.dragging(handle: 0, to: CGPoint(x: 80, y: 40)).box, CGRect(x: 50, y: 30, width: 30, height: 10), "dragging past flips cleanly")
        XCTAssertEqual(Annotation.constrained(from: .zero, to: CGPoint(x: 30, y: -10), kind: .rectangle), CGPoint(x: 30, y: -30))
        let p = Annotation.constrained(from: .zero, to: CGPoint(x: 100, y: 8), kind: .line)
        XCTAssertEqual(p.y, 0, accuracy: 0.001)
        let head = Annotation.arrowHead(from: .zero, to: CGPoint(x: 100, y: 0), width: 4)
        XCTAssertEqual(head[0], CGPoint(x: 100, y: 0))
        XCTAssertLessThan(head[1].x, 100)
        XCTAssertEqual(head[1].y, -head[2].y, accuracy: 0.001)
    }

    func testDocumentAndUndo() throws {
        var doc = EditorDocument(size: CGSize(width: 300, height: 200), scale: 2)
        XCTAssertEqual(doc.nextCounter, 1)
        var c = Annotation(kind: .counter, points: [.zero, .zero]); c.number = 4
        doc.annotations.append(c)
        XCTAssertEqual(doc.nextCounter, 5)
        doc.crop = CGRect(x: 250, y: 150, width: 100, height: 100)
        XCTAssertEqual(doc.outputRect, CGRect(x: 250, y: 150, width: 50, height: 50), "crop is limited to the picture")

        var stack = EditStack<EditorDocument>(limit: 3)
        var current = EditorDocument(size: CGSize(width: 1, height: 1), scale: 1)
        for i in 1...5 {
            stack.record(current)
            current.annotations.append(Annotation(kind: .line, points: [.zero, CGPoint(x: i, y: i)]))
        }
        XCTAssertEqual(stack.undoStates.count, 3, "undo keeps at most the limit")
        let back = stack.undo(current)!
        XCTAssertEqual(back.annotations.count, 4)
        XCTAssertTrue(stack.canRedo)
        XCTAssertEqual(stack.redo(back)?.annotations.count, 5)

        let project = EditorProject(document: doc, picture: Data([1, 2, 3]))
        let again = try EditorProject.decode(project.encoded())
        XCTAssertEqual(again.document, doc)
        XCTAssertEqual(again.picture, Data([1, 2, 3]))
    }
}

final class BeautifyTests: XCTestCase {
    func testLayout() {
        var b = Backdrop()
        XCTAssertEqual(b.layout(content: CGSize(width: 200, height: 100)).canvas, CGSize(width: 200, height: 100), "off: no change")
        b.enabled = true
        b.padding = 48
        let l = b.layout(content: CGSize(width: 200, height: 100))
        XCTAssertEqual(l.canvas, CGSize(width: 296, height: 196))
        XCTAssertEqual(l.content.origin, CGPoint(x: 48, y: 48))
        b.ratio = .square
        let sq = b.layout(content: CGSize(width: 200, height: 100))
        XCTAssertEqual(sq.canvas.width, sq.canvas.height)
        XCTAssertEqual(sq.content.size, CGSize(width: 200, height: 100), "the picture is never shrunk")
        b.ratio = .r9x16
        let tall = b.layout(content: CGSize(width: 200, height: 100)).canvas
        XCTAssertEqual(Double(tall.width / tall.height), 9.0 / 16, accuracy: 0.01)
        b.ratio = .twitter
        XCTAssertEqual(b.outputScale(canvasPixels: CGSize(width: 2400, height: 1350))!, 0.5, accuracy: 0.001)
        let (light1, _) = Backdrop.matched(edge: RGBA(1, 1, 1))
        XCTAssertLessThan(light1.r, 1, "a white picture gets a darker background")
    }

    func testSensitiveText() {
        func kinds(_ s: String) -> [SensitiveText.Kind] { SensitiveText.find(in: s).map(\.kind) }
        XCTAssertEqual(kinds("write to jane.doe@example.com now"), [.email])
        XCTAssertEqual(kinds("card 4242 4242 4242 4242 exp"), [.card])
        XCTAssertEqual(kinds("order 1234 5678 9012 3456"), [], "fails the card checksum")
        XCTAssertEqual(kinds("server 192.168.10.254 is up"), [.ip])
        XCTAssertEqual(kinds("version 1.2.3.4000"), [])
        XCTAssertEqual(kinds("export OPENAI=sk-proj-abcdefghijklmnop1234"), [.key])
        XCTAssertEqual(kinds("token ghp_0123456789abcdefghijABCDEFGHIJ"), [.key])
        XCTAssertEqual(kinds("AKIAABCDEFGHIJKLMNOP"), [.key])
        let pw = SensitiveText.find(in: "password: hunter2go")
        XCTAssertEqual(pw.map(\.text), ["hunter2go"], "only the value after 'password:' is hidden")
        XCTAssertEqual(kinds("nothing to see here"), [])
        XCTAssertEqual(SensitiveText.strengthFloor(textHeight: 20, kind: .pixelate), 14)
        XCTAssertEqual(SensitiveText.strengthFloor(textHeight: 0, kind: .blur), 0)
    }
}

final class ToolsTests: XCTestCase {
    func testColours() {
        let c = RGBA(1, 0.5, 0)
        XCTAssertEqual(ColourFormat.hex.format(c), "#FF8000")
        XCTAssertEqual(ColourFormat.hexPlain.format(c), "FF8000")
        XCTAssertEqual(ColourFormat.rgb.format(c), "rgb(255, 128, 0)")
        XCTAssertEqual(ColourFormat.hsl.format(c), "hsl(30, 100%, 50%)")
        XCTAssertEqual(ColourMath.contrast(.black, .white), 21, accuracy: 0.01)
        XCTAssertEqual(ColourMath.contrast(RGBA(0.46, 0.46, 0.46), .white), 4.6, accuracy: 0.1)
        XCTAssertEqual(ColourMath.rating(4.6), "AA")
        XCTAssertEqual(ColourMath.rating(2), "Fails")
    }

    func testQRPayloads() {
        XCTAssertEqual(QRContent.wifi(ssid: "Home;Net", password: "p:w", security: "WPA", hidden: false).payload, #"WIFI:T:WPA;S:Home\;Net;P:p\:w;;"#)
        XCTAssertEqual(QRContent.wifi(ssid: "Cafe", password: "", security: "WPA", hidden: true).payload, "WIFI:T:nopass;S:Cafe;H:true;;")
        XCTAssertEqual(QRContent.email(to: "a@b.co", subject: "Hi there", body: "").payload, "mailto:a@b.co?subject=Hi%20there")
        XCTAssertEqual(QRContent.phone("+1 (555) 010-2000").payload, "tel:+15550102000")
        XCTAssertEqual(QRContent.sms(number: "555 1234", message: "hello").payload, "SMSTO:5551234:hello")
    }

    func testCombineAndSplit() {
        let (size, rects) = Combine.layout([CGSize(width: 100, height: 50), CGSize(width: 60, height: 80)], direction: .horizontal, align: .centre, spacing: 10)
        XCTAssertEqual(size, CGSize(width: 170, height: 80))
        XCTAssertEqual(rects[0], CGRect(x: 0, y: 15, width: 100, height: 50))
        XCTAssertEqual(rects[1].minX, 110)
        let (vsize, _) = Combine.layout([CGSize(width: 100, height: 50), CGSize(width: 60, height: 80)], direction: .vertical, align: .start, spacing: 0)
        XCTAssertEqual(vsize, CGSize(width: 100, height: 130))
        let tiles = Combine.split(CGSize(width: 101, height: 51), rows: 2, columns: 2)
        XCTAssertEqual(tiles.count, 4)
        XCTAssertEqual(tiles.map { $0.width * $0.height }.reduce(0, +), 101 * 51, "tiles cover every pixel")
        XCTAssertEqual(Combine.resized(CGSize(width: 3000, height: 1500), maxSide: 1500), CGSize(width: 1500, height: 750))
        XCTAssertEqual(Combine.resized(CGSize(width: 800, height: 600), maxSide: 1500), CGSize(width: 800, height: 600), "never enlarged to a maximum")
        XCTAssertEqual(Combine.resized(CGSize(width: 800, height: 600), percent: 50), CGSize(width: 400, height: 300))
    }

    func testEdgeFinder() {
        // A 10-pixel row: same colour from 2 to 6.
        let row = [0, 0, 1, 1, 1, 1, 1, 0, 0, 0]
        let r = EdgeFinder.run(from: 4, 0, dx: 1, dy: 0, width: 10, height: 1) { x, _ in row[x] != row[4] }
        let l = EdgeFinder.run(from: 4, 0, dx: -1, dy: 0, width: 10, height: 1) { x, _ in row[x] != row[4] }
        XCTAssertEqual(l + r + 1, 5)
    }

    func testRotateAndFlip() {
        var doc = EditorDocument(size: CGSize(width: 200, height: 100), scale: 1)
        doc.annotations = [Annotation(kind: .line, points: [CGPoint(x: 10, y: 20), CGPoint(x: 50, y: 20)])]
        doc.crop = CGRect(x: 0, y: 0, width: 100, height: 50)
        let cw = doc.rotated(clockwise: true)
        XCTAssertEqual(cw.size, CGSize(width: 100, height: 200))
        XCTAssertEqual(cw.annotations[0].points[0], CGPoint(x: 80, y: 10))
        XCTAssertEqual(cw.crop, CGRect(x: 50, y: 0, width: 50, height: 100))
        XCTAssertEqual(cw.orientation, 1)
        XCTAssertEqual(cw.rotated(clockwise: false), doc, "right then left is where we started")
        XCTAssertEqual(doc.rotated(clockwise: true).rotated(clockwise: true).rotated(clockwise: true).rotated(clockwise: true), doc)
        XCTAssertEqual(doc.flipped(horizontally: true).flipped(horizontally: true), doc)
        XCTAssertEqual(doc.flipped(horizontally: false).flipped(horizontally: false), doc)
        XCTAssertEqual(cw.flipped(horizontally: true).orientation, 4 + 3, "mirror after a right turn = mirror first, then a left turn")
    }
}

final class RecordingRuleTests: XCTestCase {
    func testDiskGuard() {
        XCTAssertEqual(DiskGuard.beforeStart(free: 100_000_000), .refuse)
        XCTAssertEqual(DiskGuard.beforeStart(free: 1_000_000_000), .warn)
        XCTAssertEqual(DiskGuard.beforeStart(free: 50_000_000_000), .ok)
        XCTAssertTrue(DiskGuard.mustStop(free: 200_000_000))
        XCTAssertFalse(DiskGuard.mustStop(free: 400_000_000))
        XCTAssertEqual(DiskGuard.minutesLeft(free: 1_300_000_000, mbPerMinute: 10), 100)
        XCTAssertEqual(DiskGuard.minutesLeft(free: 1, mbPerMinute: 0), Int.max)
    }

    func testGIFOptions() {
        var g = GIFOptions()
        g.fps = 10
        XCTAssertEqual(g.frameTimes(duration: 2).count, 20)
        XCTAssertEqual(g.frameTimes(duration: 0), [])
        XCTAssertEqual(g.frameDelay, 0.1, accuracy: 0.0001)
        g.fps = 12
        XCTAssertEqual(g.frameDelay, 0.08, accuracy: 0.0001) // 8.33 hundredths rounds to 8
        g.fps = 100
        XCTAssertEqual(g.frameDelay, 0.02, accuracy: 0.0001) // never under 2 hundredths
    }

    func testPartialNames() {
        let p = PartialRecording.partialName(for: "Recording 2026-12-20")
        XCTAssertEqual(p, ".Recording 2026-12-20.partial.mov")
        XCTAssertEqual(PartialRecording.recoveredName(p), "Recording 2026-12-20 (recovered).mov")
        XCTAssertNil(PartialRecording.recoveredName("Recording.mov"))
        XCTAssertNil(PartialRecording.recoveredName(".partial.mov"))
        XCTAssertNil(PartialRecording.recoveredName(".DS_Store"))
    }

    func testKeyCaptions() {
        XCTAssertEqual(KeyCaption.caption(characters: "4", keyCode: 21, command: true, option: false, control: false, shift: true), "⇧⌘4")
        XCTAssertEqual(KeyCaption.caption(characters: "a", keyCode: 0, command: false, option: false, control: false, shift: false), "a")
        XCTAssertEqual(KeyCaption.caption(characters: "A", keyCode: 0, command: false, option: false, control: false, shift: true), "A")
        XCTAssertEqual(KeyCaption.caption(characters: "", keyCode: 123, command: false, option: true, control: false, shift: false), "⌥←")
        XCTAssertEqual(KeyCaption.caption(characters: "\r", keyCode: 36, command: false, option: false, control: false, shift: false), "↩")
        XCTAssertTrue(KeyCaption.isShortcut(command: true, control: false, option: false, keyCode: 0))
        XCTAssertFalse(KeyCaption.isShortcut(command: false, control: false, option: false, keyCode: 0))
        XCTAssertTrue(KeyCaption.isShortcut(command: false, control: false, option: false, keyCode: 36))
    }
}

final class RecordingEditTests: XCTestCase {
    func testPiecesAndTimeMapping() {
        var e = RecordingEdit(duration: 60)
        e.trimStart = 5; e.trimEnd = 55
        e.cut(TimeSpan(20, 30))
        e.setSpeed(2, for: TimeSpan(40, 50))
        let p = e.pieces
        XCTAssertEqual(p.map(\.span), [TimeSpan(5, 20), TimeSpan(30, 40), TimeSpan(40, 50), TimeSpan(50, 55)])
        XCTAssertEqual(p.map(\.speed), [1, 1, 2, 1])
        XCTAssertEqual(e.outputDuration, 15 + 10 + 5 + 5, accuracy: 1e-9)
        XCTAssertEqual(e.sourceTime(output: 0), 5, accuracy: 1e-9)
        XCTAssertEqual(e.sourceTime(output: 16), 31, accuracy: 1e-9) // after the cut
        XCTAssertEqual(e.sourceTime(output: 27), 44, accuracy: 1e-9) // 2 s into the 2× part = 4 s of the original
        XCTAssertNil(e.outputTime(source: 25))
        XCTAssertEqual(e.outputTime(source: 44)!, 27, accuracy: 1e-9)
        XCTAssertFalse(e.isUnchanged)
        XCTAssertTrue(RecordingEdit(duration: 10).isUnchanged)
    }

    func testCutsMergeAndSpeedsReplace() {
        var e = RecordingEdit(duration: 100)
        e.cut(TimeSpan(10, 20)); e.cut(TimeSpan(15, 25)); e.cut(TimeSpan(25, 30)); e.cut(TimeSpan(50, 60))
        XCTAssertEqual(e.cuts, [TimeSpan(10, 30), TimeSpan(50, 60)])
        e.setSpeed(2, for: TimeSpan(0, 40))
        e.setSpeed(4, for: TimeSpan(10, 20))
        XCTAssertEqual(e.speeds.map(\.span), [TimeSpan(0, 10), TimeSpan(10, 20), TimeSpan(20, 40)])
        XCTAssertEqual(e.speeds.map(\.factor), [2, 4, 2])
        e.setSpeed(1, for: TimeSpan(0, 40))
        XCTAssertTrue(e.speeds.isEmpty)
    }

    func testAutomaticZoomsAndEasing() {
        var track = RecordingTrack(width: 1000, height: 600)
        for i in 0...100 { track.pointer.append(.init(t: Double(i) * 0.1, x: 0.8, y: 0.2)) }
        track.clicks = [.init(t: 2, x: 0.8, y: 0.2), .init(t: 3, x: 0.8, y: 0.2), .init(t: 8.9, x: 0.1, y: 0.9), .init(t: 5, x: 0, y: 0, right: true)]
        var e = RecordingEdit(duration: 10)
        e.zooms = [ZoomSegment(span: TimeSpan(8, 9.5), level: 3, follow: false, x: 0.1, y: 0.9)]
        e.makeAutomaticZooms(from: track)
        // Clicks at 2 and 3 share one zoom (1.5 → 5.2); the click at 8.9 overlaps the manual zoom, so none is added there.
        XCTAssertEqual(e.zooms.count, 2)
        let auto = e.zooms.first { $0.automatic }!
        XCTAssertEqual(auto.span.start, 1.5, accuracy: 1e-9)
        XCTAssertEqual(auto.span.end, 5.2, accuracy: 1e-9)
        XCTAssertEqual(e.zoom(at: 0.5, track: track).scale, 1)
        XCTAssertEqual(e.zoom(at: 3, track: track).scale, 2, accuracy: 1e-9)
        let mid = e.zoom(at: 1.8, track: track).scale
        XCTAssertTrue(mid > 1 && mid < 2, "eases in (\(mid))")
        // Centre follows the pointer but the visible part stays inside the picture: 0.8 at 2× → centre 0.75.
        let z = e.zoom(at: 3, track: track)
        XCTAssertEqual(z.x, 0.75, accuracy: 1e-6)
        XCTAssertEqual(z.y, 0.25, accuracy: 1e-6)
        e.autoZoom = false
        e.makeAutomaticZooms(from: track)
        XCTAssertEqual(e.zooms.count, 1, "turning auto zoom off keeps only the user's zoom")
    }

    func testTrackFractionsAndSmoothing() {
        let area = (x: 100.0, y: 50.0, w: 200.0, h: 100.0)
        XCTAssertEqual(RecordingTrack.fraction(200, 100, in: area)!.0, 0.5, accuracy: 1e-9)
        XCTAssertNil(RecordingTrack.fraction(0, 0, in: area))
        var t = RecordingTrack(width: 200, height: 100)
        t.pointer = [.init(t: 0, x: 0, y: 0), .init(t: 1, x: 1, y: 1)]
        XCTAssertEqual(t.smoothedPointer(at: 0.5)!.0, 0, accuracy: 1e-9)
        XCTAssertEqual(t.smoothedPointer(at: 5)!.0, 1, accuracy: 1e-9)
        let data = try! JSONEncoder().encode(RecordingSidecar(fileName: "a.mp4", track: t, edit: RecordingEdit(duration: 3)))
        XCTAssertEqual(try! JSONDecoder().decode(RecordingSidecar.self, from: data).track, t)
    }
}

final class AutomationTests: XCTestCase {
    let lines = [RecognizedLine(text: "First line of a para-", x: 10, y: 10, width: 200, height: 20),
                 RecognizedLine(text: "graph goes on here", x: 10, y: 34, width: 180, height: 20)]

    func testTextLayouts() {
        XCTAssertEqual(TextOutput.text(lines, mode: .keep), "First line of a para-\ngraph goes on here")
        XCTAssertEqual(TextOutput.text(lines, mode: .paragraphs), "First line of a paragraph goes on here")
        XCTAssertFalse(TextOutput.text(lines, mode: .oneLine).contains("\n"))
        let json = TextOutput.json(lines, codes: ["https://example.org"], scale: 2)
        XCTAssertTrue(json.contains("\"y\" : 17") && json.contains("\"codes\"") && json.contains("https://example.org"), json)
    }

    func testTemplatesAndLinks() {
        let now = ISO8601DateFormatter().date(from: "2026-12-20T09:05:00Z")!
        XCTAssertEqual(TextOutput.applying(template: "", to: "x"), "x")
        XCTAssertEqual(TextOutput.applying(template: "> {text}", to: "hi"), "> hi")
        XCTAssertEqual(TextOutput.applying(template: "Note: ", to: "hi"), "Note: hi")
        XCTAssertTrue(TextOutput.applying(template: "{date} {text}", to: "hi", now: now).hasSuffix(" hi"))
        let found = TextOutput.links(in: "see https://grabwell.app/docs and example.com/faq, mail me@x.org, again https://grabwell.app/docs")
        // Bare addresses get a scheme from the system (https on current macOS); repeats are dropped.
        XCTAssertEqual(found.map { ($0.host ?? "") + $0.path }, ["grabwell.app/docs", "example.com/faq"])
        let ws = WebService("Search", "https://www.google.com/search?q={text}")
        XCTAssertEqual(ws.address(for: "a&b c")?.absoluteString, "https://www.google.com/search?q=a%26b%20c")
        XCTAssertNil(WebService("Bad", "file:///etc/{text}").address(for: "x"))
        XCTAssertNil(WebService("Bad", "javascript:{text}").address(for: "x"))
    }

    func testURLCommands() {
        func p(_ s: String) -> URLCommand? { URLCommand.parse(URL(string: s)!) }
        XCTAssertEqual(p("grabwell-capture://capture/area"), .command(.captureRegion))
        XCTAssertEqual(p("grabwell-capture://capture"), .command(.captureRegion))
        XCTAssertEqual(p("GRABWELL-CAPTURE://Capture/Screen"), .command(.captureScreen))
        XCTAssertEqual(p("grabwell-capture://text"), .command(.grabText))
        XCTAssertEqual(p("grabwell-capture://text?file=/tmp/a%20b.png"), .grabTextFromFile(path: "/tmp/a b.png"))
        XCTAssertEqual(p("grabwell-capture://record/stop"), .stopRecording)
        XCTAssertEqual(p("grabwell-capture://color"), .command(.pickColour))
        XCTAssertNil(p("grabwell-capture://edit"))
        XCTAssertNil(p("grabwell-capture://format/disk"))
        XCTAssertNil(p("https://capture/area"))
        // Every documented address is understood.
        for (path, _) in URLCommand.reference {
            XCTAssertNotNil(p("grabwell-capture://" + path), path)
        }
    }
}

final class UploadTests: XCTestCase {
    let awsSecret = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
    let awsDate = ISO8601DateFormatter().date(from: "2013-05-24T00:00:00Z")!

    func testSigV4MatchesPublishedGetObjectExample() {
        let h = S3Signer.sign(method: "GET", url: URL(string: "https://examplebucket.s3.amazonaws.com/test.txt")!,
                              headers: ["Range": "bytes=0-9"], payloadHash: S3Signer.sha256(Data()),
                              accessKey: "AKIAIOSFODNN7EXAMPLE", secret: awsSecret, region: "us-east-1", date: awsDate)
        XCTAssertEqual(h["Authorization"], "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request,SignedHeaders=host;range;x-amz-content-sha256;x-amz-date,Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
    }

    func testPresignMatchesPublishedExample() {
        let u = S3Signer.presign(url: URL(string: "https://examplebucket.s3.amazonaws.com/test.txt")!, accessKey: "AKIAIOSFODNN7EXAMPLE",
                                 secret: awsSecret, region: "us-east-1", date: awsDate, expires: 86400)
        XCTAssertTrue(u?.absoluteString.hasSuffix("X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404") == true, u?.absoluteString ?? "")
    }

    func testS3Addresses() {
        var d = S3Destination()
        d.endpoint = "https://s3.eu-west-1.amazonaws.com"; d.bucket = "shots"; d.accessKeyID = "k"
        XCTAssertEqual(d.objectURL(key: "2026/12/a b.png")?.absoluteString, "https://s3.eu-west-1.amazonaws.com/shots/2026/12/a%20b.png")
        d.pathStyle = false
        XCTAssertEqual(d.objectURL(key: "a.png")?.absoluteString, "https://shots.s3.eu-west-1.amazonaws.com/a.png")
        d.publicURL = "https://img.example.com/"
        XCTAssertEqual(d.publicLink(key: "x/y z.png"), "https://img.example.com/x/y%20z.png")
    }

    func testSXCUReadsAndBuildsMultipart() throws {
        let sxcu = """
        {"Version":"14.1.0","Name":"Example host","DestinationType":"ImageUploader, FileUploader","RequestMethod":"POST",
         "RequestURL":"https://api.example.com/upload","Headers":{"Authorization":"Bearer abc"},"Body":"MultipartFormData",
         "Arguments":{"title":"{filename}"},"FileFormName":"image","URL":"{json:data.link}","DeletionURL":"https://example.com/d/{json:data.deletehash}"}
        """
        let u = try CustomUploader.load(Data(sxcu.utf8))
        XCTAssertEqual(u.name, "Example host")
        XCTAssertTrue(u.kinds.contains(.image) && u.kinds.contains(.file) && !u.kinds.contains(.link))
        let r = try u.request(file: Data([1, 2, 3]), fileName: "shot.png", mimeType: "image/png", boundary: "B")
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.headers["Authorization"], "Bearer abc")
        XCTAssertEqual(r.headers["Content-Type"], "multipart/form-data; boundary=B")
        let body = String(decoding: r.body, as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"title\"\r\n\r\nshot.png\r\n"))
        XCTAssertTrue(body.contains("name=\"image\"; filename=\"shot.png\"\r\nContent-Type: image/png\r\n\r\n\u{1}\u{2}\u{3}\r\n--B--"))
        let res = u.result(response: #"{"data":{"link":"https://i.example.com/x.png","deletehash":"q1"}}"#, headers: [:])
        XCTAssertEqual(res.link, "https://i.example.com/x.png")
        XCTAssertEqual(res.deletion, "https://example.com/d/q1")
        XCTAssertNotNil(try? CustomUploader.load(u.exported()))
        var bad = u; bad.requestURL = "file:///etc/passwd"
        XCTAssertThrowsError(try bad.request(file: nil, fileName: "a", mimeType: "x"))
    }

    func testResponseTemplates() {
        let json = #"{"files":[{"url":"https://a/1"}],"ok":true,"n":3}"#
        XCTAssertEqual(ResponseTemplate.evaluate("{json:files[0].url}", response: json, headers: [:]), "https://a/1")
        XCTAssertEqual(ResponseTemplate.evaluate("$json:files[0].url$", response: json, headers: [:]), "https://a/1")
        XCTAssertEqual(ResponseTemplate.evaluate("n={json:n}", response: json, headers: [:]), "n=3")
        XCTAssertEqual(ResponseTemplate.evaluate("{regex:href=\"([^\"]+)\"|1}", response: #"<a href="https://b/2">"#, headers: [:]), "https://b/2")
        XCTAssertEqual(ResponseTemplate.evaluate("{header:location}", response: "", headers: ["Location": "https://c/3"]), "https://c/3")
        XCTAssertEqual(ResponseTemplate.evaluate("{response}", response: "https://d/4", headers: [:]), "https://d/4")
        let plain = CustomUploader(name: "x", requestURL: "https://x")
        XCTAssertEqual(plain.result(response: " https://e/5\n", headers: [:]).link, "https://e/5")
        XCTAssertTrue(UploadError.http(403, "").localizedDescription.contains("refused"))
        XCTAssertEqual(ImageSearch.lens("https://i/x.png")?.absoluteString, "https://lens.google.com/uploadbyurl?url=https://i/x.png")
    }
}
