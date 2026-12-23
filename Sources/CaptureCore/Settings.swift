import Foundation

/// A keyboard shortcut: a key and its modifiers.
public struct Shortcut: Codable, Hashable, Sendable {
    public var keyCode: UInt16
    /// NSEvent.ModifierFlags raw value, limited to ⌃⌥⇧⌘.
    public var modifiers: UInt
    public var keyLabel: String

    public init(keyCode: UInt16, modifiers: UInt, keyLabel: String) {
        self.keyCode = keyCode; self.modifiers = modifiers & Shortcut.mask; self.keyLabel = keyLabel
    }

    public static let control: UInt = 1 << 18, option: UInt = 1 << 19, shift: UInt = 1 << 17, command: UInt = 1 << 20
    public static let mask: UInt = control | option | shift | command

    public var display: String {
        var s = ""
        if modifiers & Shortcut.control != 0 { s += "⌃" }
        if modifiers & Shortcut.option != 0 { s += "⌥" }
        if modifiers & Shortcut.shift != 0 { s += "⇧" }
        if modifiers & Shortcut.command != 0 { s += "⌘" }
        return s + keyLabel
    }
}

/// Something a global shortcut or the menu can start.
public enum Command: String, Codable, CaseIterable, Sendable {
    case captureRegion, captureScreen, captureLastRegion, grabText, record
    // M2
    case allInOne, captureDelayed, captureAllScreens, scrollingCapture, repeatTextGrab, showHistory, pinLast
    case pickColour, measure
    case recordGIF, recordAudio, pauseRecording, drawOnScreen

    public var title: String {
        switch self {
        case .captureRegion: return "Capture Area or Window"
        case .captureScreen: return "Capture Screen"
        case .captureLastRegion: return "Capture Last Area Again"
        case .grabText: return "Grab Text"
        case .record: return "Start or Stop Recording"
        case .allInOne: return "All-in-One Capture"
        case .captureDelayed: return "Capture After a Delay"
        case .captureAllScreens: return "Capture All Screens"
        case .scrollingCapture: return "Scrolling Capture"
        case .repeatTextGrab: return "Grab Text from the Last Area Again"
        case .showHistory: return "Show Capture History"
        case .pinLast: return "Pin the Last Screenshot"
        case .pickColour: return "Pick a Colour"
        case .measure: return "Measure"
        case .recordGIF: return "Record a GIF"
        case .recordAudio: return "Record Sound Only"
        case .pauseRecording: return "Pause or Resume Recording"
        case .drawOnScreen: return "Draw on the Screen"
        }
    }

    /// Defaults: ⌃⇧ and a number, close to macOS's own ⌘⇧3/4/5 without taking them (US key codes; labels are
    /// refreshed from the user's keyboard layout at run time).
    public var defaultShortcut: Shortcut? {
        let cs = Shortcut.control | Shortcut.shift
        switch self {
        case .grabText: return Shortcut(keyCode: 19, modifiers: cs, keyLabel: "2")
        case .captureScreen: return Shortcut(keyCode: 20, modifiers: cs, keyLabel: "3")
        case .captureRegion: return Shortcut(keyCode: 21, modifiers: cs, keyLabel: "4")
        case .record: return Shortcut(keyCode: 23, modifiers: cs, keyLabel: "5")
        case .allInOne: return Shortcut(keyCode: 18, modifiers: cs, keyLabel: "1")
        default: return nil
        }
    }
}

public enum ImageFormat: String, Codable, CaseIterable, Sendable {
    case png, jpeg, heic
    public var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
    public var title: String { self == .png ? "PNG" : self == .jpeg ? "JPEG" : "HEIC" }
}

/// How a clicked window is captured.
public enum WindowCaptureStyle: String, Codable, CaseIterable, Sendable {
    /// Just the window, with its shadow, on a transparent background (like macOS's own window screenshots).
    case withShadow
    /// Just the window, without the shadow (transparent rounded corners).
    case noShadow
    /// The window's area as it looks on screen, including anything overlapping it.
    case asSeen
}

/// What a click on the menu bar icon does.
public enum StatusClick: String, Codable, CaseIterable, Sendable { case menu, captureArea, allInOne, grabText }

/// What a screenshot puts on the clipboard.
public enum ClipboardContent: String, Codable, CaseIterable, Sendable {
    /// The picture itself (pastes into chats, documents, image editors).
    case image
    /// The saved file (pastes as an attachment in Finder, Mail and chat apps).
    case file
    /// Both: apps take whichever they prefer.
    case both
}

public enum VideoCodec: String, Codable, CaseIterable, Sendable {
    case hevc, h264
    public var title: String { self == .hevc ? "HEVC (H.265): smallest files" : "H.264: plays everywhere" }
}

public enum VideoContainer: String, Codable, CaseIterable, Sendable {
    case mp4, mov
    public var fileExtension: String { rawValue }
}

/// Every user setting, with its default. Stored as one JSON value; keys missing from an older save take their
/// defaults (see `Settings.decode`).
public struct Settings: Codable, Equatable, Sendable {
    // Screenshots: what happens after a capture (ShareX's "after capture tasks").
    public var copyScreenshot = true
    public var saveScreenshot = true
    public var clipboardContent = ClipboardContent.image
    public var showPreview = true
    public var previewSeconds = 5.0
    public var playSound = true
    public var imageFormat = ImageFormat.png
    public var jpegQuality = 0.85
    /// Save at the screen's point size (half the pixels on a Retina screen) instead of full resolution.
    public var saveAtPointSize = false
    public var screenshotFolder = "~/Pictures/Grabwell Capture"
    public var screenshotName = "Screenshot {date} at {time}"
    /// Show a magnifier next to the pointer while choosing an area.
    public var showMagnifier = true
    /// Remembered last area (for Capture Last Area Again), in global top-left points.
    public var lastArea: [Double]? = nil
    /// The last area text was grabbed from (Grab Text from the Last Area Again), kept apart from screenshots.
    public var lastTextArea: [Double]? = nil
    public var windowCapture = WindowCaptureStyle.withShadow
    public var includePointer = false
    public var hideDesktopIcons = false
    /// Leave out the strip beside the camera notch in full-screen captures.
    public var cropNotch = false
    /// Snap the area's edges to nearby window edges while dragging.
    public var snapToWindows = true
    public var captureDelaySeconds = 5
    public var statusClick = StatusClick.menu
    /// Also handle macOS's own screenshots (⌘⇧3/⌘⇧4): copy each to the clipboard the moment it's saved.
    public var copySystemScreenshots = false
    /// Open each screenshot in the editor first; copying and saving happen when the editor's Done is clicked.
    public var openEditorAfterCapture = false

    // Beautify
    /// The last background used in the editor (new pictures start with it).
    public var backdrop = Backdrop()
    public var backdropPresets: [String: Backdrop] = [:]
    /// Put every screenshot on the background automatically.
    public var beautifyEveryCapture = false

    // Redaction
    /// Hide sensitive information in every screenshot before it's copied or saved.
    public var autoRedact = false
    public var redactKinds: [SensitiveText.Kind] = SensitiveText.Kind.allCases
    /// How hidden things are covered: pixelate, blur or a solid bar.
    public var redactStyle = AnnotationKind.pixelate

    // Screen tools
    public var colourFormat = ColourFormat.hex
    /// Colours picked recently, newest first (at most 12).
    public var recentColours: [RGBA] = []
    public var measureInPixels = false

    // History.
    public var historyEnabled = true
    /// Look for text in each screenshot, so history can be searched by the words in pictures.
    public var historyIndexText = true
    /// 0 = keep for ever.
    public var historyKeepDays = 0
    public var historyMaxItems = 1000
    public var recentInMenu = 8

    // Grab Text.
    public var textKeepLineBreaks = true
    public var textReadCodes = true
    public var textShowPreview = true
    /// Recognition languages (BCP 47); empty means detect automatically.
    public var textLanguages: [String] = []
    /// All the text on one line (overrides keeping line breaks).
    public var textOneLine = false
    /// Words recognition should prefer (names, product words, jargon).
    public var textCustomWords: [String] = []
    public var textCopyFormat = TextCopyFormat.plain
    /// Wraps copied text, e.g. "> {text}"; empty = the text alone.
    public var textTemplate = ""
    /// Open a link read from a QR code at once.
    public var textOpenCodeLinks = false
    /// Web pages the text can be sent to, and which one gets a button in the notice ("" = none).
    public var webServices = WebService.defaults
    public var textServiceButton = "Translate"

    // Uploads (all off until a destination is chosen).
    public var uploadImages = UploadDestination.none
    public var uploadFiles = UploadDestination.none
    public var uploadText = UploadDestination.none
    public var shortener = UploadDestination.none
    public var s3 = S3Destination()
    /// Upload each screenshot / recording automatically after it is taken.
    public var uploadAfterScreenshot = false
    public var uploadAfterRecording = false
    /// Put the link on the clipboard after an upload (replacing the picture there).
    public var copyLinkAfterUpload = true
    public var shortenLinks = false
    /// Ask before uploading anything bigger than this (MB).
    public var uploadWarnMB = 100
    public var watchedFolders: [WatchedFolder] = []

    // Automation.
    /// Other apps, scripts and Shortcuts may send grabwell-capture:// commands.
    public var allowURLCommands = true
    /// Apps offered in Open With (full paths of .app bundles).
    public var openWithApps: [String] = []
    /// Open every saved screenshot in this app too ("" = none).
    public var afterCaptureOpenWith = ""

    public var textLines: TextLines { textOneLine ? .oneLine : textKeepLineBreaks ? .keep : .paragraphs }

    // Recording.
    public var recordingPreset = RecordingPreset.standard
    public var customCodec = VideoCodec.hevc
    public var customQuality = 0.65
    public var customFPS = 30
    public var customRetina = false
    public var container = VideoContainer.mp4
    public var recordSystemAudio = false
    public var recordMicrophone = false
    public var showCursor = true
    public var countdownSeconds = 3
    public var recordingFolder = "~/Movies/Grabwell Capture"
    public var recordingName = "Recording {date} at {time}"
    /// After a recording: put the file on the clipboard (pastes as an attachment).
    public var copyRecording = true
    /// Open each new recording in the recording editor (trim, zoom, background) before sharing it.
    public var openRecordingEditor = false
    public var showRecordingPreview = true
    /// While recording: a camera bubble, click ripples, a halo around the pointer, keys pressed on screen.
    public var showCamera = false
    public var cameraSize = 180.0
    public var cameraShape = "circle"
    public var showClicks = false
    public var highlightPointer = false
    public var showKeys = false
    /// Stop by itself after this many minutes (0 = no limit).
    public var maxRecordingMinutes = 0
    public var gif = GIFOptions()
    /// Drawing on the screen: how long a stroke stays (0 = until cleared).
    public var drawFadeSeconds = 3.0

    // General.
    public var launchAtLogin = true
    public var shortcuts: [String: Shortcut] = Dictionary(uniqueKeysWithValues: Command.allCases.compactMap { c in
        c.defaultShortcut.map { (c.rawValue, $0) }
    })
    public var welcomeShown = false

    public init() {}

    public func shortcut(_ c: Command) -> Shortcut? { shortcuts[c.rawValue] }

    /// The encoder settings the chosen preset (or the custom values) stand for.
    public var encoding: Encoding {
        recordingPreset == .custom
            ? Encoding(codec: customCodec, quality: customQuality, fps: customFPS, retina: customRetina)
            : recordingPreset.encoding!
    }

    /// Reads settings saved by any version: stored keys win, missing keys keep their defaults, unreadable values
    /// fall back to the defaults one key at a time.
    public static func decode(_ data: Data?) -> Settings {
        guard let data, let stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let baseData = try? JSONEncoder().encode(Settings()),
              var merged = (try? JSONSerialization.jsonObject(with: baseData)) as? [String: Any] else { return Settings() }
        for (key, value) in stored where merged[key] != nil || key == "lastArea" {
            var trial = merged
            trial[key] = value
            if let d = try? JSONSerialization.data(withJSONObject: trial), (try? JSONDecoder().decode(Settings.self, from: d)) != nil {
                merged = trial
            }
        }
        guard let d = try? JSONSerialization.data(withJSONObject: merged) else { return Settings() }
        return (try? JSONDecoder().decode(Settings.self, from: d)) ?? Settings()
    }

    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }
}

/// Folder paths as typed by the user (with ~) → URLs.
public func expandedFolder(_ path: String) -> URL {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
}
