import AppKit
import CaptureCore
import UniformTypeIdentifiers

/// Writes captures to the clipboard and checks that they arrived. A picture is offered as PNG and TIFF; the bytes
/// are made only when an app asks for them, so the clipboard changes the instant the capture ends (no waiting for
/// a file, a preview thumbnail or a folder watcher).
enum Clipboard {
    /// Keeps each lazy picture alive until the clipboard lets go of it.
    private static var providers: [ImageProvider] = []

    @discardableResult
    static func copyImage(_ image: CGImage, fileURL: URL? = nil) -> Bool {
        let pb = System.pasteboard
        let before = pb.changeCount
        pb.clearContents()
        let item = NSPasteboardItem()
        if let fileURL { item.setString(fileURL.absoluteString, forType: .fileURL) }
        let provider = ImageProvider(image: image)
        providers = providers.suffix(3) + [provider]
        item.setDataProvider(provider, forTypes: [.png, .tiff])
        guard pb.writeObjects([item]) else { return false }
        return pb.changeCount != before && pb.types?.contains(.png) == true
    }

    @discardableResult
    static func copyFile(_ url: URL) -> Bool {
        let pb = System.pasteboard
        pb.clearContents()
        guard pb.writeObjects([url as NSURL]) else { return false }
        return pb.readObjects(forClasses: [NSURL.self])?.first as? URL == url
    }

    @discardableResult
    static func copyText(_ text: String) -> Bool {
        let pb = System.pasteboard
        pb.clearContents()
        guard pb.setString(text, forType: .string) else { return false }
        return pb.string(forType: .string) == text
    }

    static func releaseProvider(_ p: ImageProvider) { providers.removeAll { $0 === p } }
}

final class ImageProvider: NSObject, NSPasteboardItemDataProvider {
    let image: CGImage
    private var png: Data?
    init(image: CGImage) { self.image = image }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if png == nil { png = ImageFile.encode(image, format: .png, quality: 1, scale: 1) }
        switch type {
        case .png: if let png { item.setData(png, forType: .png) }
        case .tiff: if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation { item.setData(tiff, forType: .tiff) }
        default: break
        }
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) { Clipboard.releaseProvider(self) }
}

/// Encodes and saves pictures. The resolution stored in the file tells apps the true size on screen, so a Retina
/// screenshot opens at the size it was seen, not twice as big.
enum ImageFile {
    static func encode(_ image: CGImage, format: ImageFormat, quality: Double, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, format.uti.identifier as CFString, 1, nil) else { return nil }
        var props: [CFString: Any] = [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale]
        if format != .png { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}

extension ImageFormat {
    var uti: UTType { self == .png ? .png : self == .jpeg ? .jpeg : .heic }
}
