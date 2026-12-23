import AppKit
import CaptureCore
import CoreImage

/// Draws a picture and its marks. The same drawing is used on screen and for the finished picture, so what is
/// copied or saved is exactly what the editor showed. Coordinates are the picture's points, top-left origin.
final class EditorRenderer {
    let base: CGImage
    let scale: CGFloat
    private let ci = CIContext(options: [.useSoftwareRenderer: false])
    /// Blur and pixelate results, kept while their box and strength stay the same.
    private var effectCache: [String: CGImage] = [:]

    /// The picture as currently shown (turned and mirrored as the document says).
    private(set) var image: CGImage
    private var orientation = 0
    private var oriented: [Int: CGImage] = [:]

    init(base: CGImage, scale: CGFloat) {
        self.base = base
        image = base
        self.scale = scale
    }

    var pointSize: CGSize { CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }

    /// Shows the picture turned `o % 4` quarters to the right, mirrored first when `o >= 4`.
    @discardableResult
    func orient(_ o: Int) -> CGImage {
        guard o != orientation else { return image }
        orientation = o
        edgeColour = nil
        if o == 0 { image = base; return image }
        if let hit = oriented[o] { image = hit; return image }
        let turns = o % 4, mirror = o >= 4
        let w = base.width, h = base.height
        let (ow, oh) = turns % 2 == 0 ? (w, h) : (h, w)
        guard let ctx = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: base.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        // Core Graphics is y-up: a turn to the right on screen is −90° here.
        ctx.translateBy(x: CGFloat(ow) / 2, y: CGFloat(oh) / 2)
        ctx.rotate(by: -CGFloat(turns) * .pi / 2)
        if mirror { ctx.scaleBy(x: -1, y: 1) }
        ctx.draw(base, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        image = ctx.makeImage() ?? base
        oriented[o] = image
        return image
    }

    // MARK: Whole picture

    /// Draws the picture and every mark into a context already set up in flipped points.
    func draw(_ doc: EditorDocument, in ctx: CGContext, skipping hidden: UUID? = nil) {
        orient(doc.orientation)
        drawImage(image, in: CGRect(origin: .zero, size: pointSize), ctx: ctx)
        // Marks that read the picture go first, so later marks are drawn on top of them, not blurred by them.
        let ordered = doc.annotations.filter { $0.kind.readsPicture } + doc.annotations.filter { !$0.kind.readsPicture }
        var spotlightDone = false
        for a in ordered where a.id != hidden {
            if a.kind == .spotlight {
                if !spotlightDone { drawSpotlights(doc.annotations.filter { $0.kind == .spotlight }, ctx: ctx) }
                spotlightDone = true
            } else {
                draw(a, in: ctx)
            }
        }
    }

    /// The finished picture: marks drawn in, cropped, on its background if it has one, at full pixels (or at a
    /// social site's exact size).
    func flattened(_ doc: EditorDocument) -> CGImage? {
        orient(doc.orientation)
        let out = doc.outputRect
        let backdrop = doc.backdrop.flatMap { $0.enabled ? $0 : nil }
        let (canvas, content) = backdrop?.layout(content: out.size) ?? (out.size, CGRect(origin: .zero, size: out.size))
        let w = Int((canvas.width * scale).rounded()), h = Int((canvas.height * scale).rounded())
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        withAppKit(ctx) {
            if let backdrop {
                drawBackground(backdrop, canvas: canvas, content: content, ctx: ctx)
                ctx.saveGState()
                ctx.addPath(contentShape(backdrop, content))
                ctx.clip()
                ctx.translateBy(x: content.minX - out.minX, y: content.minY - out.minY)
                draw(doc, in: ctx)
                ctx.restoreGState()
                drawOverlay(backdrop, canvas: canvas, content: content, ctx: ctx)
            } else {
                ctx.translateBy(x: -out.minX, y: -out.minY)
                draw(doc, in: ctx)
            }
        }
        guard let img = ctx.makeImage() else { return nil }
        if let backdrop, let target = backdrop.ratio.pixelSize, abs(CGFloat(img.width) - target.width) > 0.5 {
            return img.scaled(to: target)
        }
        return img
    }

    // MARK: Backdrop

    func contentShape(_ b: Backdrop, _ content: CGRect) -> CGPath {
        let r = min(b.cornerRadius, min(content.width, content.height) / 2)
        return CGPath(roundedRect: content, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private var edgeColour: RGBA?

    /// The average colour around the picture's edge (for a matching background).
    func averageEdge() -> RGBA {
        if let edgeColour { return edgeColour }
        let n = 32
        var buf = [UInt8](repeating: 0, count: n * n * 4)
        let ctx = CGContext(data: &buf, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        var r = 0.0, g = 0.0, b = 0.0, count = 0.0
        for y in 0..<n { for x in 0..<n where x == 0 || y == 0 || x == n - 1 || y == n - 1 {
            let i = (y * n + x) * 4
            r += Double(buf[i]); g += Double(buf[i + 1]); b += Double(buf[i + 2]); count += 1
        } }
        let c = RGBA(r / count / 255, g / count / 255, b / count / 255)
        edgeColour = c
        return c
    }

    /// The background, and the shadow the picture casts on it.
    func drawBackground(_ b: Backdrop, canvas: CGSize, content: CGRect, ctx: CGContext) {
        let all = CGRect(origin: .zero, size: canvas)
        var colours: (RGBA, RGBA)?
        switch b.fill {
        case .gradient: colours = (b.from, b.to)
        case .solid: colours = (b.from, b.from)
        case .matched: colours = Backdrop.matched(edge: averageEdge())
        case .transparent: colours = nil
        }
        if let (c1, c2) = colours {
            if c1 == c2 {
                ctx.setFillColor(c1.cgColor)
                ctx.fill(all)
            } else if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [c1.cgColor, c2.cgColor] as CFArray, locations: [0, 1]) {
                let a = b.gradientAngle * .pi / 180
                let half = hypot(canvas.width, canvas.height) / 2
                let c = CGPoint(x: all.midX, y: all.midY)
                let d = CGPoint(x: cos(a) * half, y: sin(a) * half)
                ctx.drawLinearGradient(g, start: CGPoint(x: c.x - d.x, y: c.y - d.y), end: CGPoint(x: c.x + d.x, y: c.y + d.y),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        }
        if b.shadow > 0 {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: b.shadow / 4), blur: b.shadow, color: CGColor(gray: 0, alpha: 0.45))
            ctx.addPath(contentShape(b, content))
            ctx.setFillColor(.white)
            ctx.fillPath()
            ctx.restoreGState()
        }
    }

    /// The border and the watermark, on top.
    func drawOverlay(_ b: Backdrop, canvas: CGSize, content: CGRect, ctx: CGContext) {
        if b.border {
            ctx.saveGState()
            ctx.addPath(contentShape(b, content.insetBy(dx: 0.5, dy: 0.5)))
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.25))
            ctx.setLineWidth(1)
            ctx.strokePath()
            ctx.restoreGState()
        }
        let text = b.watermark.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        let size = max(11, min(28, canvas.height * 0.035))
        let bg = b.fill == .transparent ? RGBA.white : (b.fill == .matched ? Backdrop.matched(edge: averageEdge()).1 : b.to)
        let s = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold),
                                                              .foregroundColor: NSColor(cgColor: bg.contrasting.cgColor)!.withAlphaComponent(0.75)])
        let ts = s.size()
        let m = max(8, min(b.padding / 2 - ts.height / 2, 24))
        let p: CGPoint
        switch b.watermarkCorner {
        case .bottomRight: p = CGPoint(x: canvas.width - ts.width - m, y: canvas.height - ts.height - m)
        case .bottomLeft: p = CGPoint(x: m, y: canvas.height - ts.height - m)
        case .topRight: p = CGPoint(x: canvas.width - ts.width - m, y: m)
        case .topLeft: p = CGPoint(x: m, y: m)
        case .bottomCentre: p = CGPoint(x: (canvas.width - ts.width) / 2, y: canvas.height - ts.height - m)
        }
        s.draw(at: p)
    }

    /// Runs AppKit drawing (text) against a flipped Core Graphics context.
    func withAppKit(_ ctx: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: One mark

    func draw(_ a: Annotation, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let color = a.color.cgColor
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(a.width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let r = a.box
        switch a.kind {
        case .rectangle:
            if a.filled { ctx.fill(r) } else { ctx.stroke(r.insetBy(dx: a.width / 2, dy: a.width / 2)) }
        case .ellipse:
            if a.filled { ctx.fillEllipse(in: r) } else { ctx.strokeEllipse(in: r.insetBy(dx: a.width / 2, dy: a.width / 2)) }
        case .line:
            guard a.points.count > 1 else { return }
            ctx.strokeLineSegments(between: [a.points[0], a.points[1]])
        case .arrow:
            guard a.points.count > 1 else { return }
            let head = Annotation.arrowHead(from: a.points[0], to: a.points[1], width: a.width)
            // The shaft stops inside the head, so its round end doesn't poke through the point.
            let mid = CGPoint(x: (head[1].x + head[2].x) / 2, y: (head[1].y + head[2].y) / 2)
            ctx.strokeLineSegments(between: [a.points[0], mid])
            ctx.beginPath()
            ctx.addLines(between: head)
            ctx.closePath()
            ctx.fillPath()
        case .pen, .highlighter:
            if a.kind == .highlighter { ctx.setBlendMode(.multiply); ctx.setStrokeColor(a.color.cgColor.copy(alpha: 0.5) ?? color) }
            if a.points.count == 1 {
                let p = a.points[0]
                ctx.fillEllipse(in: CGRect(x: p.x - a.width / 2, y: p.y - a.width / 2, width: a.width, height: a.width))
                return
            }
            ctx.addPath(EditorRenderer.smoothPath(a.points))
            ctx.strokePath()
        case .text:
            drawText(a, ctx: ctx)
        case .counter:
            let d = a.fontSize * 1.5
            let c = CGPoint(x: r.midX, y: r.midY)
            let circle = CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
            ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: CGColor(gray: 0, alpha: 0.35))
            ctx.fillEllipse(in: circle)
            ctx.setShadow(offset: .zero, blur: 0)
            let label = a.counterStyle.label(a.number)
            let font = NSFont.systemFont(ofSize: label.count > 2 ? a.fontSize * 0.6 : a.fontSize * 0.75, weight: .bold)
            let s = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor(cgColor: a.color.contrasting.cgColor)!])
            let size = s.size()
            s.draw(at: CGPoint(x: c.x - size.width / 2, y: c.y - size.height / 2))
        case .blur, .pixelate:
            guard let img = effect(a) else { return }
            drawImage(img, in: r, ctx: ctx)
        case .redact:
            ctx.fill(r)
        case .magnifier:
            drawMagnifier(a, ctx: ctx)
        case .spotlight:
            drawSpotlights([a], ctx: ctx)
        }
    }

    // MARK: Text

    static func textAttributes(_ a: Annotation) -> [NSAttributedString.Key: Any] {
        let fg = a.textBackground ? a.color.contrasting : a.color
        var attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: a.fontSize, weight: .semibold),
                                                    .foregroundColor: NSColor(cgColor: fg.cgColor)!]
        if !a.textBackground {
            // A thin outline in the contrasting colour keeps text readable on any picture.
            attrs[.strokeColor] = NSColor(cgColor: a.color.contrasting.cgColor)!
            attrs[.strokeWidth] = -2.5
        }
        return attrs
    }

    static let textPadding: CGFloat = 6

    /// The size text takes up (for selecting it and placing the editing field).
    static func textSize(_ a: Annotation) -> CGSize {
        let s = NSAttributedString(string: a.text.isEmpty ? " " : a.text, attributes: textAttributes(a))
        let r = s.boundingRect(with: CGSize(width: 4000, height: 4000), options: [.usesLineFragmentOrigin])
        return CGSize(width: ceil(r.width) + textPadding * 2, height: ceil(r.height) + textPadding * 2)
    }

    private func drawText(_ a: Annotation, ctx: CGContext) {
        guard let origin = a.points.first, !a.text.isEmpty else { return }
        let size = EditorRenderer.textSize(a)
        if a.textBackground {
            let path = CGPath(roundedRect: CGRect(origin: origin, size: size), cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(a.color.cgColor)
            ctx.fillPath()
        }
        NSAttributedString(string: a.text, attributes: EditorRenderer.textAttributes(a))
            .draw(with: CGRect(x: origin.x + EditorRenderer.textPadding, y: origin.y + EditorRenderer.textPadding,
                               width: size.width, height: size.height), options: [.usesLineFragmentOrigin])
    }

    // MARK: Effects

    /// Blur or pixelate of the picture under a box, cut to the box.
    private func effect(_ a: Annotation) -> CGImage? {
        let r = a.box.intersection(CGRect(origin: .zero, size: pointSize))
        guard !r.isEmpty, r.width >= 1, r.height >= 1 else { return nil }
        let strength = a.effectiveStrength
        let key = "\(orientation) \(a.kind.rawValue) \(r.integral) \(strength)"
        if let hit = effectCache[key] { return hit }
        // Picture pixels, bottom-left origin for Core Image.
        let px = CGRect(x: r.minX * scale, y: CGFloat(image.height) - r.maxY * scale, width: r.width * scale, height: r.height * scale).integral
        let input = CIImage(cgImage: image)
        let output: CIImage?
        if a.kind == .blur {
            let f = CIFilter(name: "CIGaussianBlur")!
            // Only the pixels under the box feed the blur, so nothing from outside leaks in or gives anything away.
            f.setValue(input.cropped(to: px).clampedToExtent(), forKey: kCIInputImageKey)
            f.setValue(strength * scale, forKey: kCIInputRadiusKey)
            output = f.outputImage?.cropped(to: px)
        } else {
            let f = CIFilter(name: "CIPixellate")!
            f.setValue(input.cropped(to: px).clampedToExtent(), forKey: kCIInputImageKey)
            f.setValue(max(2, strength * scale), forKey: kCIInputScaleKey)
            f.setValue(CIVector(x: px.minX, y: px.minY), forKey: kCIInputCenterKey)
            output = f.outputImage?.cropped(to: px)
        }
        guard let output, let img = ci.createCGImage(output, from: px) else { return nil }
        if effectCache.count > 40 { effectCache.removeAll() }
        effectCache[key] = img
        return img
    }

    private func drawMagnifier(_ a: Annotation, ctx: CGContext) {
        let r = a.box
        guard r.width > 2, r.height > 2 else { return }
        let zoom = max(1.2, a.strength)
        // The middle of the box, enlarged to fill it.
        let srcSize = CGSize(width: r.width / zoom, height: r.height / zoom)
        let src = CGRect(x: r.midX - srcSize.width / 2, y: r.midY - srcSize.height / 2, width: srcSize.width, height: srcSize.height)
        let px = CGRect(x: src.minX * scale, y: src.minY * scale, width: src.width * scale, height: src.height * scale).integral
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: CGColor(gray: 0, alpha: 0.4))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillEllipse(in: r)
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addEllipse(in: r)
        ctx.clip()
        ctx.interpolationQuality = .none
        if let part = image.cropping(to: px) { drawImage(part, in: r, ctx: ctx) }
        ctx.restoreGState()
        ctx.setStrokeColor(a.color.cgColor)
        ctx.setLineWidth(max(2, a.width / 1.5))
        ctx.strokeEllipse(in: r)
    }

    /// Darkens everything outside the spotlight boxes (all of them together).
    private func drawSpotlights(_ spots: [Annotation], ctx: CGContext) {
        guard let first = spots.first else { return }
        let path = CGMutablePath()
        path.addRect(CGRect(origin: .zero, size: pointSize))
        for s in spots { path.addPath(CGPath(roundedRect: s.box, cornerWidth: 8, cornerHeight: 8, transform: nil)) }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(CGColor(gray: 0, alpha: min(0.9, max(0.1, first.strength))))
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
    }

    // MARK: Helpers

    /// Draws an image the right way up in a flipped context.
    func drawImage(_ img: CGImage, in r: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: r.maxY + r.minY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: r)
        ctx.restoreGState()
    }

    /// A smooth curve through the points (midpoint quadratic curves), so freehand lines don't look jagged.
    static func smoothPath(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = pts.first else { return path }
        path.move(to: first)
        if pts.count < 3 {
            for p in pts.dropFirst() { path.addLine(to: p) }
            return path
        }
        for i in 1..<pts.count - 1 {
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: pts[i])
        }
        path.addLine(to: pts[pts.count - 1])
        return path
    }
}
