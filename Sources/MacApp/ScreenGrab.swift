import AppKit
import CaptureCore
import ScreenCaptureKit

/// One screen as it looked the moment a capture started. The area chooser draws this still picture, so what the
/// user selects is exactly what they saw when they pressed the key (menus and hover states included), and the
/// result is ready the instant they let go: no second capture, no delay.
struct FrozenScreen {
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    /// Full pixels (Retina screens: twice the points).
    let image: CGImage
    var scale: CGFloat { CGFloat(image.width) / screen.frame.width }
}

/// A window on screen, front to back, for "click a window to capture it".
struct WindowInfo {
    /// AppKit global coordinates (bottom-left origin).
    let frame: CGRect
    let owner: String
    let title: String
    var windowID: CGWindowID = 0
}

enum ScreenGrab {
    /// Whether macOS lets us read the screen (System Settings › Privacy & Security › Screen & System Audio Recording).
    static var hasPermission: Bool { System.selfTest ? true : CGPreflightScreenCaptureAccess() }

    /// Asks macOS to add us to the Screen Recording list (macOS shows its own prompt the first time only).
    static func requestPermission() {
        if System.selfTest { return System.record("request screen recording") }
        _ = CGRequestScreenCaptureAccess()
    }

    struct Options {
        var pointer = false
        var hideDesktopIcons = false
    }

    /// What to leave out of a capture: our own windows, and the desktop icons when asked.
    private static func filter(for display: SCDisplay, content: SCShareableContent, options: Options) -> SCContentFilter {
        var excluded = content.windows.filter { $0.owningApplication?.processID == getpid() }
        if options.hideDesktopIcons {
            let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
            excluded += content.windows.filter { $0.owningApplication?.bundleIdentifier == "com.apple.finder" && $0.windowLayer == iconLevel }
        }
        return SCContentFilter(display: display, excludingWindows: excluded)
    }

    /// Captures every screen as it is now, leaving out our own windows.
    @MainActor
    static func freezeAllScreens(_ options: Options = Options()) async throws -> [FrozenScreen] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var result: [FrozenScreen] = []
        for screen in NSScreen.screens {
            guard let id = screen.displayID, let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let config = SCStreamConfiguration()
            config.width = Int(CGFloat(display.width) * screen.backingScaleFactor)
            config.height = Int(CGFloat(display.height) * screen.backingScaleFactor)
            config.showsCursor = options.pointer
            config.captureResolution = .best
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter(for: display, content: content, options: options),
                                                                   configuration: config)
            result.append(FrozenScreen(screen: screen, displayID: id, image: image))
        }
        return result
    }

    /// A fresh capture of one area of one display (top-left points), as it is now: for delayed and scrolling
    /// captures, where the screen changes after the area was chosen.
    static func captureLive(displayID: CGDirectDisplayID, area: CGRect, scale: CGFloat, options: Options = Options()) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw RecorderError.message(L("That screen is no longer connected."))
        }
        let config = SCStreamConfiguration()
        config.sourceRect = area
        config.width = max(1, Int(area.width * scale))
        config.height = max(1, Int(area.height * scale))
        config.showsCursor = options.pointer
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter(for: display, content: content, options: options),
                                                          configuration: config)
    }

    /// Just one window, on a transparent background, with or without its shadow (like macOS's window screenshots).
    static func captureWindow(_ windowID: CGWindowID, shadow: Bool, scale: CGFloat) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
            throw RecorderError.message(L("That window has closed."))
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.ignoreShadowsSingleWindow = !shadow
        // The filter knows the window's full extent (with the shadow when kept) and its pixel scale.
        let size = filter.contentRect.size, px = CGFloat(filter.pointPixelScale)
        config.width = Int(size.width * (px > 0 ? px : scale))
        config.height = Int(size.height * (px > 0 ? px : scale))
        config.shouldBeOpaque = false
        config.showsCursor = false
        config.captureResolution = .best
        if #available(macOS 14.2, *) { config.includeChildWindows = true }
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Every screen in one picture, laid out as they are arranged, at the sharpest screen's scale.
    static func joined(_ frozen: [FrozenScreen]) -> (CGImage, CGFloat)? {
        guard !frozen.isEmpty else { return nil }
        if frozen.count == 1 { return (frozen[0].image, frozen[0].scale) }
        let union = frozen.map(\.screen.frame).reduce(CGRect.null) { $0.union($1) }
        let scale = frozen.map(\.scale).max() ?? 1
        guard let ctx = CGContext(data: nil, width: Int(union.width * scale), height: Int(union.height * scale), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        for f in frozen {
            let r = f.screen.frame
            ctx.draw(f.image, in: CGRect(x: (r.minX - union.minX) * scale, y: (r.minY - union.minY) * scale,
                                         width: r.width * scale, height: r.height * scale))
        }
        return ctx.makeImage().map { ($0, scale) }
    }

    /// Normal windows on screen, front to back, without ours (for picking a window with one click).
    static func windowsOnScreen() -> [WindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let me = getpid()
        return list.compactMap { w -> WindowInfo? in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int32) != me,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let b = w[kCGWindowBounds as String] as? [String: Double] else { return nil }
            let cg = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard cg.width >= 40, cg.height >= 40 else { return nil }
            return WindowInfo(frame: Geometry.appKitFrame(fromCG: cg, mainScreenHeight: mainHeight),
                              owner: w[kCGWindowOwnerName as String] as? String ?? "",
                              title: w[kCGWindowName as String] as? String ?? "",
                              windowID: w[kCGWindowNumber as String] as? CGWindowID ?? 0)
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

extension CGImage {
    func cropped(toPixels r: CGRect) -> CGImage? { r.isEmpty ? nil : cropping(to: r) }

    /// A copy at an exact pixel size.
    func scaled(to size: CGSize) -> CGImage {
        let w = max(1, Int(size.width.rounded())), h = max(1, Int(size.height.rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return self }
        ctx.interpolationQuality = .high
        ctx.draw(self, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? self
    }

    /// A smaller copy (for saving at point size).
    func scaled(by f: CGFloat) -> CGImage {
        let w = max(1, Int(CGFloat(width) * f)), h = max(1, Int(CGFloat(height) * f))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return self }
        ctx.interpolationQuality = .high
        ctx.draw(self, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? self
    }
}
