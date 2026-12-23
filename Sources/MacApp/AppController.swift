import AVFoundation
import AppKit
import CaptureCore
import ServiceManagement

/// The menu bar icon, its menu, the global shortcuts, and the flow of each capture.
final class AppController: NSObject, NSMenuDelegate {
    let model: AppModel
    let afterCapture: AfterCapture
    let textGrab: TextGrab
    let history: HistoryKeeper
    private var statusItem: NSStatusItem?
    private var hotKeys: [Command: HotKey] = [:]
    private(set) var hotKeyProblems: [Command: HotKey.Problem] = [:]
    private var freezing = false
    private var lastHotKey: [Command: Date] = [:]
    private var scrollCapture: ScrollCapture?
    private let delayFrame = RecordingFrame()
    private let delayCountdown = Countdown()
    /// Files we saved ourselves, so the macOS-screenshot watcher doesn't copy them a second time.
    private var ownFiles: Set<String> = []
    private lazy var systemWatcher = SystemScreenshotWatcher { [weak self] url in self?.systemScreenshotArrived(url) }
    private var menuWindows: [WindowInfo] = []

    // Recording state.
    private var recorder: Recorder?
    private var recordingStarted: Date?
    private var recordingTimer: Timer?
    private let recordingFrame = RecordingFrame()
    private let countdown = Countdown()
    private var stopping = false

    // Shrink Video state.
    private var shrinker: Shrinker?
    private let shrinkWindow = ShrinkWindow()

    /// Clicks and pointer noted during a recording, and the edits made to recordings.
    lazy var recordingData = RecordingDataStore(folder: history.folder.deletingLastPathComponent().appendingPathComponent("Recording data"))
    private var tracker: RecordingTracker?

    /// Uploads: custom uploaders live as .sxcu files in the app's data folder.
    lazy var uploads = UploadManager(model: model, folder: history.folder.deletingLastPathComponent().appendingPathComponent("Uploaders"))
    private var watchers: [SystemScreenshotWatcher] = []
    /// Captures started by a grabwell-capture:// address are never uploaded automatically.
    private var noAutoUploadUntil = Date.distantPast

    lazy var settingsWindow = SettingsWindowController(controller: self)
    lazy var welcomeWindow = WelcomeWindowController(controller: self)
    lazy var historyWindow = HistoryWindowController(controller: self)
    lazy var webCaptureWindow: WebCaptureWindow = {
        let w = WebCaptureWindow()
        w.onImage = { [weak self] image, scale, host in self?.afterCapture.handle(image, scale: max(scale, 1), appName: host) }
        return w
    }()

    /// `historyFolder` defaults to a "History" folder next to the scratch folder (the self-test's temporary folder).
    init(model: AppModel, scratchFolder: URL, historyFolder: URL? = nil) {
        self.model = model
        afterCapture = AfterCapture(model: model, scratchFolder: scratchFolder)
        textGrab = TextGrab(model: model)
        history = HistoryKeeper(model: model, folder: historyFolder ?? scratchFolder.deletingLastPathComponent().appendingPathComponent("History"))
        super.init()
        afterCapture.onCaptured = { [weak self] image, file, app in
            guard let self else { return }
            if let file { ownFiles.insert(file.path) }
            history.addScreenshot(image, file: file, app: app)
            if model.settings.uploadAfterScreenshot, uploads.canUpload, Date() > noAutoUploadUntil {
                upload(image: image, file: file, automatic: true)
            }
        }
        afterCapture.onPin = { image, scale in PinWindow.pin(image, scale: scale) }
        afterCapture.onEdit = { [weak self] image, scale, file in
            EditorWindowController.open(image: image, scale: scale, source: file, app: self)
        }
        textGrab.onText = { [weak self] text, image in self?.history.addText(text, image: image) }
        afterCapture.onCopyText = { [weak self] image in self?.textGrab.handle(image) }
        afterCapture.onUpload = { [weak self] image, file in self?.upload(image: image, file: file) }
        afterCapture.uploadAvailable = { [weak self] in self?.uploads.canUpload == true }
    }

    func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.setAccessibilityLabel(appName)
        statusItem = item
        updateStatusItem()
        registerHotKeys()
        applyLaunchAtLogin()
        textGrab.warmUp()
        applySystemWatcher()
        applyWatchedFolders()
        history.prune()
        if !System.selfTest { recoverInterruptedRecordings() }
        model.onChange = { [weak self] old, new in
            guard let self else { return }
            if old.shortcuts != new.shortcuts { self.registerHotKeys() }
            if old.launchAtLogin != new.launchAtLogin { self.applyLaunchAtLogin() }
            if old.copySystemScreenshots != new.copySystemScreenshots { self.applySystemWatcher() }
            if old.watchedFolders != new.watchedFolders { self.applyWatchedFolders() }
            if old.historyKeepDays != new.historyKeepDays || old.historyMaxItems != new.historyMaxItems { self.history.prune() }
        }
        if !model.settings.welcomeShown || !ScreenGrab.hasPermission {
            welcomeWindow.show()
            model.settings.welcomeShown = true
        }
    }

    // MARK: Shortcuts

    func registerHotKeys() {
        guard !System.selfTest else { return }
        hotKeyProblems = [:]
        for c in Command.allCases {
            let key = hotKeys[c] ?? HotKey { [weak self] in self?.hotKeyPressed(c) }
            hotKeys[c] = key
            if let problem = key.register(KeyLabel.refreshed(model.settings.shortcut(c))) { hotKeyProblems[c] = problem }
        }
    }

    /// A held or bounced key fires again within a moment; only the first press counts.
    private func hotKeyPressed(_ c: Command) {
        let now = Date()
        if let last = lastHotKey[c], now.timeIntervalSince(last) < 0.35 { return }
        lastHotKey[c] = now
        run(c)
    }

    func run(_ c: Command, fromMenu: Bool = false) {
        // From the menu, give it a moment to fade so it isn't in the picture.
        let delay = fromMenu ? 0.25 : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            switch c {
            case .captureRegion: capture(.screenshot)
            case .captureScreen: capture(.screenshot, wholeScreen: true)
            case .captureLastRegion: capture(.screenshot, lastArea: true)
            case .grabText: capture(.text)
            case .record: toggleRecording()
            case .recordGIF: toggleRecording(.gif)
            case .recordAudio: toggleRecording(.audio)
            case .pauseRecording: togglePause()
            case .drawOnScreen: toggleDrawing()
            case .allInOne: capture(.allInOne)
            case .captureDelayed: capture(.delayed)
            case .captureAllScreens: captureAllScreens()
            case .scrollingCapture: capture(.scroll)
            case .repeatTextGrab: capture(.text, lastArea: true)
            case .showHistory: showHistory()
            case .pinLast: pinLast()
            case .pickColour: screenTool(.colour)
            case .measure: screenTool(.measure)
            }
        }
    }

    // MARK: Capture

    func capture(_ purpose: SelectionPurpose, wholeScreen: Bool = false, lastArea: Bool = false) {
        guard !SelectionOverlay.isShowing, !freezing, scrollCapture == nil else { return }
        let s = model.settings
        let frontApp = NSWorkspace.shared.frontmostApplication?.localizedName
        let windows = ScreenGrab.windowsOnScreen()
        // The pointer and desktop icons only matter in a picture taken from the frozen screen.
        let pictureNow = purpose == .screenshot || purpose == .pin || purpose == .allInOne
        let grab = ScreenGrab.Options(pointer: pictureNow && s.includePointer, hideDesktopIcons: s.hideDesktopIcons)
        freeze(grab) { [self] frozen in
            if wholeScreen {
                let mouse = NSEvent.mouseLocation
                let f = frozen.first { $0.screen.frame.contains(mouse) } ?? frozen[0]
                deliver(Selection(frozen: f, rect: wholeScreenRect(f), wholeScreen: true, window: nil), purpose: purpose, app: frontApp)
            } else if lastArea, let selection = remembered(purpose == .text ? s.lastTextArea : s.lastArea, in: frozen) {
                deliver(selection, purpose: purpose, app: frontApp)
            } else {
                SelectionOverlay.show(frozen: frozen, windows: windows, purpose: purpose,
                                      options: .init(magnifier: s.showMagnifier, snap: s.snapToWindows)) { sel in
                    guard let sel else { return }
                    self.deliver(sel, purpose: purpose, app: sel.window?.owner ?? frontApp)
                }
            }
        }
    }

    /// Takes the still picture of every screen, or explains why it couldn't.
    private func freeze(_ options: ScreenGrab.Options, then: @escaping ([FrozenScreen]) -> Void) {
        guard ScreenGrab.hasPermission else {
            ScreenGrab.requestPermission()
            welcomeWindow.show()
            return
        }
        freezing = true
        Task { @MainActor in
            defer { self.freezing = false }
            do {
                let frozen = try await ScreenGrab.freezeAllScreens(options)
                if !frozen.isEmpty { then(frozen) }
            } catch {
                System.play(.failed)
                Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't capture the screen"),
                                        detail: error.localizedDescription + "\n" + L("Check Screen Recording in System Settings › Privacy & Security."),
                                        isError: true, actions: [(L("Open Settings"), { System.open(.screenRecording) })]), seconds: 10)
            }
        }
    }

    /// The whole screen, less the strip beside the camera housing when asked ("Leave out the notch").
    private func wholeScreenRect(_ f: FrozenScreen) -> CGRect {
        let size = f.screen.frame.size
        let notch = model.settings.cropNotch ? f.screen.safeAreaInsets.top : 0
        return CGRect(x: 0, y: 0, width: size.width, height: size.height - notch)
    }

    func captureAllScreens() {
        let s = model.settings
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        freeze(.init(pointer: s.includePointer, hideDesktopIcons: s.hideDesktopIcons)) { [self] frozen in
            guard let (image, scale) = ScreenGrab.joined(frozen) else { return }
            afterCapture.handle(image, scale: scale, appName: app)
        }
    }

    /// A remembered area, on whichever screen now holds it.
    private func remembered(_ area: [Double]?, in frozen: [FrozenScreen]) -> Selection? {
        guard let a = area, a.count == 4 else { return nil }
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let global = CGRect(x: a[0], y: mainHeight - a[1] - a[3], width: a[2], height: a[3])
        guard let f = frozen.first(where: { $0.screen.frame.contains(CGPoint(x: global.midX, y: global.midY)) }) else { return nil }
        let local = global.offsetBy(dx: -f.screen.frame.minX, dy: -f.screen.frame.minY)
            .intersection(CGRect(origin: .zero, size: f.screen.frame.size))
        return local.isEmpty ? nil : Selection(frozen: f, rect: local, wholeScreen: false, window: nil)
    }

    func deliver(_ sel: Selection, purpose: SelectionPurpose, app: String?) {
        var purpose = purpose
        if purpose == .allInOne {
            guard let action = sel.action, action != .allInOne else { return }
            purpose = action
        }
        switch purpose {
        case .screenshot, .pin, .edit:
            if !sel.wholeScreen { model.settings.lastArea = sel.globalTopLeft }
            picture(of: sel) { [self] image in
                if purpose == .edit || (purpose == .screenshot && model.settings.openEditorAfterCapture) {
                    // Copying and saving wait for the editor's Done, then run as usual on the edited picture.
                    EditorWindowController.open(image: image, scale: sel.frozen.scale, source: nil, app: self) { [weak self] edited, scale in
                        self?.afterCapture.handle(edited, scale: scale, appName: app)
                    }
                } else if purpose == .pin {
                    PinWindow.pin(image, scale: sel.frozen.scale, near: CGPoint(x: sel.global.minX, y: sel.global.maxY))
                    history.addScreenshot(image, file: nil, app: app)
                } else {
                    afterCapture.handle(image, scale: sel.frozen.scale, appName: app)
                }
            }
        case .text:
            if !sel.wholeScreen { model.settings.lastTextArea = sel.globalTopLeft }
            guard let image = sel.image else { return }
            textGrab.handle(image)
        case .record:
            startRecording(sel)
        case .scroll:
            let job = ScrollCapture(selection: sel, pointer: false) { [weak self] image in
                guard let self else { return }
                scrollCapture = nil
                if let image { afterCapture.handle(image, scale: sel.frozen.scale, appName: app) }
            }
            scrollCapture = job
            job.start()
        case .delayed:
            if !sel.wholeScreen { model.settings.lastArea = sel.globalTopLeft }
            captureAfterDelay(sel, app: app)
        case .allInOne:
            break
        }
    }

    /// The picture for a screenshot: a clicked window on its own (with or without its shadow, even if other windows
    /// covered it), or the area exactly as it looked when the key was pressed.
    private func picture(of sel: Selection, then: @escaping (CGImage) -> Void) {
        let style = model.settings.windowCapture
        guard let w = sel.window, w.windowID != 0, style != .asSeen, !System.selfTest else {
            if let image = sel.image { then(image) }
            return
        }
        Task { @MainActor in
            if let image = try? await ScreenGrab.captureWindow(w.windowID, shadow: style == .withShadow, scale: sel.frozen.scale) {
                then(image)
            } else if let image = sel.image {
                then(image) // The window closed or can't be captured alone: use what was on screen.
            }
        }
    }

    /// Capture After a Delay: the area is outlined, a countdown runs (time to open a menu or hover something), then
    /// the area is captured as it is at that moment.
    private func captureAfterDelay(_ sel: Selection, app: String?) {
        let s = model.settings
        if !sel.wholeScreen { delayFrame.show(around: sel.global) }
        delayCountdown.run(seconds: s.captureDelaySeconds, in: sel.global) { [self] in
            delayFrame.hide()
            if System.selfTest, let image = sel.image { return afterCapture.handle(image, scale: sel.frozen.scale, appName: app) }
            Task { @MainActor in
                do {
                    let image = try await ScreenGrab.captureLive(displayID: sel.frozen.displayID, area: sel.displayTopLeft, scale: sel.frozen.scale,
                                                                 options: .init(pointer: s.includePointer, hideDesktopIcons: s.hideDesktopIcons))
                    afterCapture.handle(image, scale: sel.frozen.scale, appName: app)
                } catch {
                    System.play(.failed)
                    Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't capture the screen"),
                                            detail: error.localizedDescription, isError: true), seconds: 10)
                }
            }
        }
    }

    // MARK: History and pins

    func showHistory() { historyWindow.show() }

    func pinLast() {
        guard let item = history.lastScreenshot, let image = history.loadImage(item) else {
            Toast.show(ToastContent(symbol: "pin", title: L("Nothing to pin yet"), detail: L("Take a screenshot first."), isError: true), seconds: 4)
            return
        }
        PinWindow.pin(image, scale: NSScreen.main?.backingScaleFactor ?? 2)
    }

    // MARK: macOS's own screenshots

    func applySystemWatcher() {
        guard !System.selfTest else { return }
        if model.settings.copySystemScreenshots { systemWatcher.start(folder: MacScreenshotSettings.folder) } else { systemWatcher.stop() }
    }

    /// A screenshot taken with macOS's keys has just been saved: put it on the clipboard at once.
    func systemScreenshotArrived(_ url: URL) {
        guard !ownFiles.contains(url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        let s = model.settings
        let copied: Bool
        switch s.clipboardContent {
        case .image: copied = Clipboard.copyImage(image)
        case .file: copied = Clipboard.copyFile(url)
        case .both: copied = Clipboard.copyImage(image, fileURL: url)
        }
        history.addScreenshot(image, file: url, app: nil)
        if !copied {
            System.play(.failed)
            Toast.show(ToastContent(image: NSImage(cgImage: image, size: .zero), title: L("Couldn't copy the macOS screenshot"),
                                    detail: url.lastPathComponent, file: url, isError: true), seconds: 8)
        } else if s.showPreview {
            Toast.show(ToastContent(image: NSImage(cgImage: image, size: .zero), title: L("macOS screenshot copied"),
                                    detail: url.lastPathComponent, file: url, actions: [(L("Show in Finder"), { System.reveal(url) })]),
                       seconds: s.previewSeconds)
        }
    }

    // MARK: Recording

    enum RecordingKind { case video, gif, audio }

    var isRecording: Bool { recorder != nil }
    var isRecordingPaused: Bool { pauseBegan != nil }
    private var pendingKind = RecordingKind.video
    private var recordingKind = RecordingKind.video
    private var recordingSelection: Selection?
    /// The file the user gets (the recorder writes a hidden crash-safe file first).
    private var recordingTarget: URL?
    private var pauseBegan: Date?
    private var pausedTotal: TimeInterval = 0
    private var overlay: RecordingOverlay?
    private var camera: CameraBubble?
    private var lastDiskCheck = Date.distantPast
    /// Keeps the Mac and its display awake while recording.
    private var awake: NSObjectProtocol?
    /// Seconds recorded so far, not counting pauses.
    var recordedSeconds: TimeInterval {
        guard let started = recordingStarted else { return 0 }
        return Date().timeIntervalSince(started) - pausedTotal - (pauseBegan.map { Date().timeIntervalSince($0) } ?? 0)
    }

    func toggleRecording(_ kind: RecordingKind = .video) {
        if countdown.running {
            countdown.cancel()
            recordingFrame.hide()
            return
        }
        if recorder != nil { return stopRecording() }
        pendingKind = kind
        if kind == .audio { return startAudioRecording() }
        capture(.record)
    }

    private func recordingsFolder() -> URL { expandedFolder(model.settings.recordingFolder) }

    /// Refuses to start on a nearly full disk, and warns when there's room for little more than a few minutes.
    private func diskAllowsRecording() -> Bool {
        let free = PostRecording.freeSpace(at: recordingsFolder())
        switch DiskGuard.beforeStart(free: free) {
        case .ok: return true
        case .refuse:
            System.play(.failed)
            Toast.show(ToastContent(symbol: "externaldrive.badge.exclamationmark", title: L("Not enough disk space to record"),
                                    detail: String(format: L("Only %@ is free. Free up some space or choose another recordings folder in Settings."), formatBytes(free)),
                                    isError: true, actions: [(L("Settings…"), { [weak self] in self?.settingsWindow.show() })]), seconds: 10)
            return false
        case .warn:
            let minutes = DiskGuard.minutesLeft(free: free, mbPerMinute: model.settings.encoding.estimatedMBPerMinute())
            Toast.show(ToastContent(symbol: "externaldrive", title: L("The disk is nearly full"),
                                    detail: String(format: L("%@ free, about %d minutes of recording. It stops safely before the disk is full."), formatBytes(free), max(0, minutes))),
                       seconds: 6)
            return true
        }
    }

    private func startRecording(_ sel: Selection) {
        let s = model.settings
        guard diskAllowsRecording() else { return }
        recordingSelection = sel
        recordingKind = pendingKind
        let screenFrame = sel.frozen.screen.frame
        let global = sel.rect.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY)
        let begin = { [self] (mic: Bool) in
            if !sel.wholeScreen { recordingFrame.show(around: global) }
            prepareLayers(sel, global: global) { [self] in
                countdown.run(seconds: s.countdownSeconds, in: global) { [self] in
                    beginRecording(sel, microphone: mic)
                }
            }
        }
        // GIFs have no sound.
        guard s.recordMicrophone, recordingKind != .gif else { return begin(false) }
        withMicrophone(begin)
    }

    private func withMicrophone(_ begin: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: begin(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { begin(ok) } }
        default:
            Toast.show(ToastContent(symbol: "mic.slash", title: L("Recording without the microphone"),
                                    detail: L("macOS doesn't allow the microphone for this app."),
                                    isError: true, actions: [(L("Open Settings"), { System.open(.microphone) })]), seconds: 8)
            begin(false)
        }
    }

    /// The camera bubble and the clicks / keys / drawing layer, shown before the countdown so they're in the first frame.
    private func prepareLayers(_ sel: Selection, global: CGRect, then: @escaping () -> Void) {
        let s = model.settings
        let o = RecordingOverlay(showClicks: s.showClicks, highlightPointer: s.highlightPointer,
                                 showKeys: s.showKeys && RecordingOverlay.canSeeKeys, drawFadeSeconds: s.drawFadeSeconds)
        o.show(on: [sel.frozen.screen])
        overlay = o
        if s.showKeys, !RecordingOverlay.canSeeKeys {
            Toast.show(ToastContent(symbol: "keyboard", title: L("Keys can't be shown"),
                                    detail: L("Showing the keys you press needs Accessibility permission."),
                                    isError: true, actions: [(L("Open Settings"), { System.open(.accessibility) })]), seconds: 8)
        }
        guard s.showCamera else { return then() }
        let bubble = CameraBubble()
        bubble.show(size: s.cameraSize, circle: s.cameraShape == "circle", near: global) { [weak self] ok in
            if ok { self?.camera = bubble } else {
                Toast.show(ToastContent(symbol: "video.slash", title: L("Recording without the camera"),
                                        detail: L("No camera was found, or macOS doesn't allow the camera for this app."),
                                        isError: true, actions: [(L("Open Settings"), { System.open(.camera) })]), seconds: 8)
            }
            then()
        }
    }

    private func hideLayers() {
        overlay?.hide(); overlay = nil
        camera?.hide(); camera = nil
    }

    /// Sound only: no area to choose; system sound and the microphone as set (the microphone if neither is set).
    private func startAudioRecording() {
        guard diskAllowsRecording(), let screen = NSScreen.main,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return }
        recordingKind = .audio
        recordingSelection = nil
        let s = model.settings
        let go = { [self] (mic: Bool) in
            guard mic || s.recordSystemAudio else {
                return Toast.show(ToastContent(symbol: "mic.slash", title: L("Nothing to record"),
                                               detail: L("Allow the microphone, or turn on system sound in Settings › Recording."), isError: true), seconds: 8)
            }
            let url = FileNaming.uniqueURL(folder: recordingsFolder(), name: FileNaming.name(pattern: s.recordingName), ext: "m4a")
            var o = Recorder.Options(displayID: id, area: nil, scale: 1, encoding: s.encoding, container: .mp4,
                                     systemAudio: s.recordSystemAudio, microphone: mic, showCursor: false, output: url)
            o.audioOnly = true
            launch(o, target: url)
        }
        if s.recordMicrophone || !s.recordSystemAudio { withMicrophone(go) } else { go(false) }
    }

    private func beginRecording(_ sel: Selection, microphone: Bool) {
        let s = model.settings
        let screenFrame = sel.frozen.screen.frame
        let folder = recordingsFolder()
        let name = FileNaming.name(pattern: s.recordingName)
        let target: URL
        if recordingKind == .gif {
            target = FileNaming.uniqueURL(folder: folder, name: name, ext: "gif")
        } else {
            target = FileNaming.uniqueURL(folder: folder, name: name, ext: s.container.fileExtension)
        }
        // Always recorded first as a crash-safe MOV (written in pieces) under a hidden name; finished files are renamed
        // or rewritten when the recording stops, and anything cut short is recovered at the next start.
        let partial = folder.appendingPathComponent(PartialRecording.partialName(for: target.deletingPathExtension().lastPathComponent))
        var ids = overlay?.windowIDs ?? []
        if let c = camera?.windowID { ids.append(c) }
        var options = Recorder.Options(
            displayID: sel.frozen.displayID,
            area: sel.wholeScreen ? nil : Geometry.topLeft(sel.rect, viewHeight: screenFrame.height),
            scale: sel.frozen.scale, encoding: s.encoding, container: .mov,
            systemAudio: s.recordSystemAudio && recordingKind != .gif, microphone: microphone, showCursor: s.showCursor, output: partial)
        options.includeWindows = ids
        launch(options, target: target)
    }

    private func launch(_ options: Recorder.Options, target: URL) {
        let r = Recorder()
        r.onFailure = { [weak self] message, saved in self?.recordingFailed(message, saved: saved) }
        recorder = r
        recordingTarget = target
        Task { @MainActor in
            do {
                try await r.start(options)
                recordingStarted = Date()
                if !options.audioOnly {
                    let screen = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == options.displayID }
                    if let screen {
                        let f = screen.frame
                        let area = options.area.map { CGRect(x: f.minX + $0.minX, y: f.maxY - $0.maxY, width: $0.width, height: $0.height) } ?? f
                        let t = RecordingTracker(areaGlobal: area) { [weak self] in
                            guard let self, recordingStarted != nil, pauseBegan == nil else { return nil }
                            return recordedSeconds
                        }
                        t.start()
                        tracker = t
                    }
                }
                awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Recording the screen")
                pausedTotal = 0
                pauseBegan = nil
                let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.recordingTick() }
                }
                RunLoop.main.add(timer, forMode: .common)
                recordingTimer = timer
                updateStatusItem()
            } catch {
                recorder = nil
                recordingFrame.hide()
                hideLayers()
                System.play(.failed)
                Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't start recording"),
                                        detail: error.localizedDescription, isError: true), seconds: 10)
            }
        }
    }

    /// Once a second: the time in the menu bar, the time limit, and (every 10 s) the free disk space.
    private func recordingTick() {
        updateStatusItem()
        let s = model.settings
        if s.maxRecordingMinutes > 0, recordedSeconds >= Double(s.maxRecordingMinutes) * 60 {
            return stopRecording(note: String(format: L("Stopped at the %d-minute limit set in Settings."), s.maxRecordingMinutes))
        }
        if Date().timeIntervalSince(lastDiskCheck) >= 10 {
            lastDiskCheck = Date()
            if DiskGuard.mustStop(free: PostRecording.freeSpace(at: recordingsFolder())) {
                stopRecording(note: L("Stopped because the disk is nearly full. Everything recorded until now is kept."))
            }
        }
    }

    func togglePause() {
        guard let r = recorder, !stopping else { return }
        let pause = pauseBegan == nil
        guard r.setPaused(pause) else { return }
        if pause { pauseBegan = Date() } else if let b = pauseBegan { pausedTotal += Date().timeIntervalSince(b); pauseBegan = nil }
        recordingFrame.setPaused(pause)
        updateStatusItem()
    }

    func toggleDrawing() {
        guard let o = overlay else {
            return Toast.show(ToastContent(symbol: "pencil.tip", title: L("Drawing works while recording"),
                                           detail: L("Start a screen recording, then draw on the screen with this shortcut or from the menu.")), seconds: 5)
        }
        o.setDrawing(!o.drawing)
    }

    private func resetRecordingState() {
        _ = tracker?.stop(); tracker = nil
        if let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
        recorder = nil
        stopping = false
        recordingStarted = nil
        recordingTimer?.invalidate()
        recordingTimer = nil
        pauseBegan = nil
        pausedTotal = 0
        recordingFrame.hide()
        hideLayers()
        updateStatusItem()
    }

    func stopRecording(note: String? = nil, then: (() -> Void)? = nil) {
        guard let r = recorder, !stopping else { return }
        stopping = true
        let seconds = recordedSeconds
        let kind = recordingKind
        let target = recordingTarget
        let track = tracker?.stop()
        tracker = nil
        Task { @MainActor in
            let url = await r.stop()
            resetRecordingState()
            if let url, let target { await finish(url, target: target, kind: kind, seconds: seconds, note: note, track: track) }
            then?()
        }
    }

    /// Restart: throws away what was recorded and starts again on the same area.
    @objc func restartRecording() {
        guard let sel = recordingSelection, recordingKind != .audio else { return cancelRecording() }
        let kind = recordingKind
        discardRecording { [weak self] in
            self?.pendingKind = kind
            self?.startRecording(sel)
        }
    }

    @objc func cancelRecording() {
        discardRecording {
            Toast.show(ToastContent(symbol: "trash", title: L("Recording discarded"), detail: ""), seconds: 3)
        }
    }

    private func discardRecording(then: @escaping () -> Void) {
        guard let r = recorder, !stopping else { return }
        stopping = true
        Task { @MainActor in
            let url = await r.stop()
            if let url { try? FileManager.default.removeItem(at: url) }
            resetRecordingState()
            then()
        }
    }

    /// Turns the crash-safe file into what the user asked for: renamed (MOV, sound), rewritten as a fast-start MP4,
    /// or made into a GIF.
    @MainActor
    private func finish(_ partial: URL, target: URL, kind: RecordingKind, seconds: Double, note: String?, track: RecordingTrack? = nil) async {
        let fm = FileManager.default
        let keepTrack = { (url: URL) in
            if let track, kind == .video { self.recordingData.save(RecordingSidecar(fileName: url.lastPathComponent, track: track), for: url) }
        }
        if partial == target { keepTrack(target); return await recordingSaved(target, seconds: seconds, note: note) }
        do {
            switch kind {
            case .gif:
                shrinkWindow.fileName = target.lastPathComponent
                shrinkWindow.progress = 0
                shrinkWindow.note = L("Making the GIF")
                shrinkWindow.onCancel = {}
                if seconds > 20 { shrinkWindow.show() }
                try await PostRecording.gif(from: partial, to: target, options: model.settings.gif) { p in
                    DispatchQueue.main.async { self.shrinkWindow.progress = p }
                }
                shrinkWindow.close()
                try? fm.removeItem(at: partial)
            case .video, .audio:
                if target.pathExtension.lowercased() == "mp4" {
                    try await PostRecording.remux(partial, to: target)
                    try? fm.removeItem(at: partial)
                } else {
                    try fm.moveItem(at: partial, to: target)
                }
            }
            keepTrack(target)
            await recordingSaved(target, seconds: seconds, note: note)
        } catch {
            shrinkWindow.close()
            // Keep the recording whatever happens: show it under a visible name.
            let kept = FileNaming.uniqueURL(folder: target.deletingLastPathComponent(), name: target.deletingPathExtension().lastPathComponent, ext: "mov")
            let saved = (try? fm.moveItem(at: partial, to: kept)) != nil ? kept : partial
            keepTrack(saved)
            System.play(.failed)
            Toast.show(ToastContent(symbol: "exclamationmark.triangle",
                                    title: kind == .gif ? L("Couldn't make the GIF") : L("Couldn't write the MP4 file"),
                                    detail: error.localizedDescription + "\n" + String(format: L("The recording is kept as %@."), saved.lastPathComponent),
                                    file: saved, isError: true, actions: [(L("Show in Finder"), { System.reveal(saved) })]), seconds: 15)
            await recordingSaved(saved, seconds: seconds, note: nil, quiet: true)
        }
    }

    private func recordingFailed(_ message: String, saved: URL?) {
        let target = recordingTarget
        let kind = recordingKind
        resetRecordingState()
        System.play(.failed)
        var kept = saved
        if let saved, let target, kind != .gif, (try? FileManager.default.moveItem(at: saved, to: target.deletingPathExtension().appendingPathExtension("mov"))) != nil {
            kept = target.deletingPathExtension().appendingPathExtension("mov")
        }
        var detail = message
        if let kept { detail += "\n" + String(format: L("What was recorded until then is saved as %@."), kept.lastPathComponent) }
        Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("The recording stopped"), detail: detail, file: kept, isError: true,
                                actions: kept.map { url in [(L("Show in Finder"), { System.reveal(url) })] } ?? []), seconds: 15)
    }

    /// Recordings cut short last time (the app or the Mac stopped mid-recording) are given back under a visible name.
    func recoverInterruptedRecordings() {
        let found = PostRecording.recoverPartials(in: recordingsFolder())
        guard let first = found.first else { return }
        Toast.show(ToastContent(symbol: "arrow.uturn.backward.circle", title: L("Recovered a recording that was cut short"),
                                detail: found.count == 1 ? first.lastPathComponent : String(format: L("%d recordings"), found.count),
                                file: first, actions: [(L("Show in Finder"), { System.reveal(first) })]), seconds: 12)
    }

    @MainActor
    private func recordingSaved(_ url: URL, seconds: Double, note: String? = nil, quiet: Bool = false) async {
        let s = model.settings
        if s.copyRecording { Clipboard.copyFile(url) }
        ownFiles.insert(url.path)
        let thumb = url.pathExtension == "m4a" ? nil : url.pathExtension == "gif" ? NSImage(contentsOf: url) : await Self.thumbnail(url)
        history.addRecording(url, seconds: seconds, thumbnail: thumb)
        let editable = RecordingEditorWindowController.canEdit(url)
        if s.uploadAfterRecording, !quiet, uploads.canUpload, Date() > noAutoUploadUntil { upload(file: url, automatic: true) }
        if editable, s.openRecordingEditor, !quiet { RecordingEditorWindowController.open(url, app: self) }
        guard !quiet, s.showRecordingPreview || note != nil else { return }
        var detail = "\(formatDuration(seconds)) · \(formatBytes(Shrinker.size(url))) · \(url.lastPathComponent)"
        if let note { detail = note + "\n" + detail }
        Toast.show(ToastContent(image: thumb, symbol: url.pathExtension == "m4a" ? "waveform" : "film",
                                title: s.copyRecording ? L("Recording saved and copied") : L("Recording saved"),
                                detail: detail, file: url,
                                actions: (editable ? [(L("Edit"), { [weak self] in RecordingEditorWindowController.open(url, app: self) })] : [])
                                    + [(L("Show in Finder"), { System.reveal(url) })]),
                   seconds: max(s.previewSeconds, note == nil ? 6 : 12))
    }

    /// A video exported from the recording editor: copied as recordings are, kept in the history, and shown.
    @MainActor
    func recordingExported(_ url: URL) {
        let s = model.settings
        if s.copyRecording { Clipboard.copyFile(url) }
        ownFiles.insert(url.path)
        Task { @MainActor in
            let thumb = url.pathExtension == "gif" ? NSImage(contentsOf: url) : await Self.thumbnail(url)
            history.addRecording(url, seconds: 0, thumbnail: thumb)
            Toast.show(ToastContent(image: thumb, symbol: "film", title: s.copyRecording ? L("Exported and copied") : L("Exported"),
                                    detail: "\(formatBytes(Shrinker.size(url))) · \(url.lastPathComponent)", file: url,
                                    actions: [(L("Show in Finder"), { System.reveal(url) })]), seconds: max(s.previewSeconds, 8))
        }
    }

    // MARK: Uploads

    /// Uploads a capture (its saved file, or the picture encoded as set for screenshots) and copies the link.
    func upload(image: CGImage, file: URL?, automatic: Bool = false) {
        if let file, FileManager.default.fileExists(atPath: file.path) { return upload(file: file, automatic: automatic) }
        let s = model.settings
        guard let data = ImageFile.encode(image, format: s.imageFormat, quality: s.jpegQuality, scale: 2) else { return }
        let name = FileNaming.name(pattern: s.screenshotName) + "." + s.imageFormat.fileExtension
        send(data: data, name: name, kind: .image, historyID: history.store.items.first { $0.kind == .screenshot }?.id, file: nil, automatic: automatic)
    }

    func upload(file: URL, automatic: Bool = false) {
        let size = Shrinker.size(file)
        let s = model.settings
        if !automatic, !System.selfTest, s.uploadWarnMB > 0, size > Int64(s.uploadWarnMB) * 1_000_000 {
            let a = NSAlert()
            a.messageText = String(format: L("Upload %@?"), formatBytes(size))
            a.informativeText = String(format: L("“%@” is larger than %d MB."), file.lastPathComponent, s.uploadWarnMB)
            a.addButton(withTitle: L("Upload"))
            a.addButton(withTitle: L("Cancel"))
            NSApp.activate()
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return }
        send(data: data, name: file.lastPathComponent, kind: UploadManager.kind(of: file), historyID: nil, file: file, automatic: automatic)
    }

    func upload(_ item: HistoryItem) {
        if item.kind == .text {
            return send(data: Data(item.text.utf8), name: "Text.txt", kind: .text, historyID: item.id, file: nil, automatic: false)
        }
        if let f = item.fileURL { upload(file: f) }
    }

    private func send(data: Data, name: String, kind: UploadKind, historyID: UUID?, file: URL?, automatic: Bool, done: ((String?) -> Void)? = nil) {
        let started = Date()
        var finished = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if !finished {
                Toast.show(ToastContent(symbol: "icloud.and.arrow.up", title: L("Uploading…"), detail: "\(name) · \(formatBytes(Int64(data.count)))"), seconds: 600)
            }
        }
        Task { @MainActor in
            do {
                let r = try await uploads.upload(data: data, fileName: name, kind: kind)
                finished = true
                guard let link = r.link else { throw UploadError.noLink("") }
                history.setLink(link, deletion: r.deletion, id: historyID, file: file)
                let s = model.settings
                let copied = s.copyLinkAfterUpload && Clipboard.copyText(link)
                System.play(.done)
                var actions: [(String, () -> Void)] = [(L("Open Link"), { if let u = URL(string: link) { System.open(u) } })]
                if !copied { actions.insert((L("Copy Link"), { Clipboard.copyText(link) }), at: 0) }
                Toast.show(ToastContent(symbol: "link", title: copied ? L("Uploaded, link copied") : L("Uploaded"),
                                        detail: link + String(format: L(" · %.1f s"), Date().timeIntervalSince(started)), actions: actions),
                           seconds: max(s.previewSeconds, 6))
                done?(link)
            } catch {
                finished = true
                System.play(.failed)
                Toast.show(ToastContent(symbol: "exclamationmark.icloud", title: L("Upload failed"), detail: UploadManager.explain(error), isError: true,
                                        actions: [(L("Try Again"), { [weak self] in
                                            self?.send(data: data, name: name, kind: kind, historyID: historyID, file: file, automatic: automatic, done: done)
                                        }), (L("Settings…"), { [weak self] in self?.settingsWindow.show() })]), seconds: 15)
                done?(nil)
            }
        }
    }

    /// A double-clicked .sxcu uploader file: added after asking, optionally as the place pictures go.
    func installUploader(_ url: URL) {
        guard let u = try? CustomUploader.load(Data(contentsOf: url)) else {
            return Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("That isn't an uploader file"), detail: url.lastPathComponent, isError: true), seconds: 6)
        }
        let a = NSAlert()
        a.messageText = String(format: L("Add the uploader “%@”?"), u.name)
        let host = URL(string: u.requestURL)?.host ?? u.requestURL
        a.informativeText = String(format: L("Files you upload with it are sent to %@. Only add uploader files from people you trust."), host)
        a.addButton(withTitle: L("Add and Use for Pictures"))
        a.addButton(withTitle: L("Add"))
        a.addButton(withTitle: L("Cancel"))
        NSApp.activate()
        let answer = System.selfTest ? .alertFirstButtonReturn : a.runModal()
        guard answer != .alertThirdButtonReturn, let name = try? uploads.add(u) else { return }
        if answer == .alertFirstButtonReturn {
            if u.kinds.contains(.image) { model.settings.uploadImages = .custom(name) }
            else if u.kinds.contains(.link) { model.settings.shortener = .custom(name) }
            else if u.kinds.contains(.file) { model.settings.uploadFiles = .custom(name) }
        }
        Toast.show(ToastContent(symbol: "icloud.and.arrow.up", title: String(format: L("Uploader “%@” added"), name), detail: host), seconds: 5)
    }

    @objc func uploadFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = L("Choose files to upload.")
        panel.prompt = L("Upload")
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        for u in panel.urls { upload(file: u) }
    }

    /// Uploads what's on the clipboard: a picture, files, or text (a link is shortened instead when a shortener is set).
    @objc func uploadClipboard() {
        let pb = System.pasteboard
        if let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            return files.forEach { upload(file: $0) }
        }
        if let img = clipboardImage() { return upload(image: img, file: nil) }
        guard let text = pb.string(forType: .string), !text.isEmpty else {
            return Toast.show(ToastContent(symbol: "doc.on.clipboard", title: L("Nothing to upload on the clipboard"), detail: "", isError: true), seconds: 4)
        }
        if let u = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme?.hasPrefix("http") == true, model.settings.shortener != .none {
            return shortenLink(u.absoluteString)
        }
        send(data: Data(text.utf8), name: "Text.txt", kind: .text, historyID: nil, file: nil, automatic: false)
    }

    func shortenLink(_ link: String) {
        Task { @MainActor in
            do {
                let short = try await uploads.shorten(link)
                Clipboard.copyText(short)
                Toast.show(ToastContent(symbol: "link", title: L("Short link copied"), detail: short), seconds: 6)
            } catch {
                System.play(.failed)
                Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't shorten the link"), detail: UploadManager.explain(error), isError: true), seconds: 10)
            }
        }
    }

    @objc func uploadLastScreenshot() {
        if let item = history.lastScreenshot { upload(item) }
    }

    @objc func copyLastLink() {
        if let link = history.lastUpload?.link { Clipboard.copyText(link) }
    }

    /// Folders whose new files are uploaded as they appear.
    func applyWatchedFolders() {
        watchers.forEach { $0.stop() }
        watchers.removeAll()
        guard !System.selfTest else { return }
        for w in model.settings.watchedFolders {
            let watcher = SystemScreenshotWatcher { [weak self] url in
                guard let self, uploads.canUpload, !ownFiles.contains(url.path) else { return }
                upload(file: url, automatic: true)
            }
            watcher.anyFile = true
            watcher.start(folder: URL(fileURLWithPath: (w.path as NSString).expandingTildeInPath))
            watchers.append(watcher)
        }
    }

    private func uploadMenu() -> NSMenuItem {
        let top = NSMenuItem(title: L("Upload"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        func add(_ title: String, _ sel: Selector, enabled: Bool = true) {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            it.target = self
            it.isEnabled = enabled
            sub.addItem(it)
        }
        add(L("Upload Files…"), #selector(uploadFile))
        add(L("Upload the Clipboard"), #selector(uploadClipboard))
        add(L("Upload the Last Screenshot"), #selector(uploadLastScreenshot), enabled: history.lastScreenshot != nil)
        if let last = history.lastUpload?.link {
            sub.addItem(.separator())
            add(String(format: L("Copy the Last Link (%@)"), String(last.prefix(40))), #selector(copyLastLink))
        }
        top.submenu = sub
        return top
    }

    // MARK: Grab Text from files and the clipboard

    @objc func grabTextFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .pdf]
        panel.message = L("Choose a picture to read the text from.")
        panel.prompt = L("Grab Text")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        textGrab.handle(file: url)
    }

    @objc func grabTextFromClipboard() {
        guard let img = clipboardImage() else {
            return Toast.show(ToastContent(symbol: "doc.on.clipboard", title: L("No picture on the clipboard"), detail: "", isError: true), seconds: 4)
        }
        textGrab.handle(img)
    }

    // MARK: Commands from other apps (grabwell-capture://)

    /// Runs a grabwell-capture:// address. Returns false when it isn't understood or commands are switched off.
    @discardableResult
    func handleURL(_ url: URL) -> Bool {
        guard model.settings.allowURLCommands else {
            Toast.show(ToastContent(symbol: "hand.raised", title: L("Commands from other apps are switched off"),
                                    detail: L("Turn them on in Settings › Automation."), isError: true,
                                    actions: [(L("Settings…"), { [weak self] in self?.settingsWindow.show() })]), seconds: 6)
            return false
        }
        guard let c = URLCommand.parse(url) else {
            Toast.show(ToastContent(symbol: "questionmark.circle", title: L("Unknown command"), detail: url.absoluteString, isError: true), seconds: 6)
            return false
        }
        func file(_ path: String) -> URL? {
            let u = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: u.path) { return u }
            Toast.show(ToastContent(symbol: "questionmark.folder", title: L("File not found"), detail: path, isError: true), seconds: 6)
            return nil
        }
        switch c {
        case .command(let cmd):
            noAutoUploadUntil = Date().addingTimeInterval(120)
            run(cmd)
        case .stopRecording: if isRecording { stopRecording() }
        case .settings: settingsWindow.show()
        case .openEditor(let p): if let u = file(p) { EditorWindowController.open(file: u, app: self) }
        case .grabTextFromFile(let p): if let u = file(p) { textGrab.handle(file: u) }
        case .editRecording(let p):
            if let u = file(p) {
                guard RecordingEditorWindowController.canEdit(u) else { return false }
                RecordingEditorWindowController.open(u, app: self)
            }
        }
        return true
    }

    @objc func editRecording() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.message = L("Choose a recording to trim, zoom or put on a background. The recording is kept as it is.")
        panel.prompt = L("Edit")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        RecordingEditorWindowController.open(url, app: self)
    }

    @objc func editLastRecording() {
        if let url = history.lastRecording { RecordingEditorWindowController.open(url, app: self) }
    }

    // MARK: Convert a video to a GIF

    @objc func convertToGIF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.message = L("Choose a video to turn into an animated GIF. The video is kept.")
        panel.prompt = L("Make GIF")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        convertToGIF(url)
    }

    func convertToGIF(_ url: URL, done: ((URL?) -> Void)? = nil) {
        let target = FileNaming.uniqueURL(folder: url.deletingLastPathComponent(), name: url.deletingPathExtension().lastPathComponent, ext: "gif")
        let task = Task { @MainActor in
            do {
                try await PostRecording.gif(from: url, to: target, options: model.settings.gif) { p in
                    DispatchQueue.main.async { self.shrinkWindow.progress = p }
                }
                shrinkWindow.close()
                done?(target)
                if done == nil {
                    Toast.show(ToastContent(image: NSImage(contentsOf: target), symbol: "photo.on.rectangle", title: L("GIF made"),
                                            detail: "\(formatBytes(Shrinker.size(target))) · \(target.lastPathComponent)",
                                            file: target, actions: [(L("Show in Finder"), { System.reveal(target) })]), seconds: 10)
                }
            } catch {
                shrinkWindow.close()
                try? FileManager.default.removeItem(at: target)
                done?(nil)
                if done == nil, !(error is CancellationError) {
                    System.play(.failed)
                    Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't make the GIF"),
                                            detail: error.localizedDescription, isError: true), seconds: 10)
                }
            }
        }
        if done == nil {
            shrinkWindow.fileName = url.lastPathComponent
            shrinkWindow.progress = 0
            shrinkWindow.note = L("Making the GIF")
            shrinkWindow.onCancel = { task.cancel() }
            shrinkWindow.show()
        }
    }

    static func thumbnail(_ url: URL) async -> NSImage? {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 480, height: 480)
        guard let cg = try? await g.image(at: .zero).image else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }

    // MARK: Shrink a Video

    @objc func shrinkVideo() {
        if shrinker != nil { return shrinkWindow.show() }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.allowsMultipleSelection = true
        panel.message = L("Choose recordings to make smaller. The originals are kept.")
        panel.prompt = L("Shrink")
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        shrink(panel.urls)
    }

    func shrink(_ files: [URL]) {
        guard let first = files.first else { return }
        let s = model.settings
        let job = Shrinker()
        shrinker = job
        shrinkWindow.fileName = first.lastPathComponent
        shrinkWindow.progress = 0
        shrinkWindow.note = String(format: L("%@ now, using the “%@” recording setting"), formatBytes(Shrinker.size(first)), s.recordingPreset.title)
        shrinkWindow.onCancel = { job.cancel() }
        shrinkWindow.show()
        Task { @MainActor in
            do {
                let out = Shrinker.outputURL(for: first, container: s.container)
                let r = try await job.shrink(first, to: out, encoding: s.encoding, container: s.container) { p in
                    DispatchQueue.main.async { self.shrinkWindow.progress = p }
                }
                let pct = r.before > 0 ? Int((Double(r.after) / Double(r.before) * 100).rounded()) : 100
                Toast.show(ToastContent(image: await Self.thumbnail(r.output), symbol: "film", title: L("Video shrunk"),
                                        detail: "\(formatBytes(r.before)) → \(formatBytes(r.after)) (\(pct)%)\n\(r.output.lastPathComponent)",
                                        file: r.output, actions: [(L("Show in Finder"), { System.reveal(r.output) })]), seconds: 12)
            } catch is CancellationError {
            } catch {
                System.play(.failed)
                Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't shrink the video"),
                                        detail: error.localizedDescription, isError: true), seconds: 10)
            }
            shrinker = nil
            shrinkWindow.close()
            if files.count > 1 { shrink(Array(files.dropFirst())) }
        }
    }

    // MARK: Menu bar

    @objc private func statusItemClicked() {
        let rightClick = NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true
        if isRecording, !rightClick { return stopRecording() }
        if !rightClick {
            switch model.settings.statusClick {
            case .menu: break
            case .captureArea: return run(.captureRegion)
            case .allInOne: return run(.allInOne)
            case .grabText: return run(.grabText)
            }
        }
        guard let item = statusItem else { return }
        item.menu = buildMenu()
        item.button?.performClick(nil)
        item.menu = nil
    }

    func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        if recordingStarted != nil {
            let paused = isRecordingPaused
            button.image = NSImage(systemSymbolName: paused ? "pause.circle.fill" : "record.circle.fill", accessibilityDescription: paused ? L("Paused") : L("Recording"))
            button.contentTintColor = paused ? .systemOrange : .systemRed
            button.title = " " + formatDuration(recordedSeconds)
            button.imagePosition = .imageLeading
            button.toolTip = paused ? L("Recording paused. Click to stop; right-click for more.") : L("Recording. Click to stop; right-click for more.")
        } else {
            button.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: appName)
            button.contentTintColor = nil
            button.title = ""
            button.imagePosition = .imageOnly
            button.toolTip = appName
        }
    }


    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let s = model.settings
        func item(_ title: String, _ command: Command?, action: Selector? = nil, enabled: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action ?? #selector(menuCommand(_:)), keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            if let command {
                item.representedObject = command.rawValue
                if let s = KeyLabel.refreshed(s.shortcut(command)) {
                    item.keyEquivalent = s.keyLabel.count == 1 ? s.keyLabel.lowercased() : ""
                    item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: s.modifiers)
                }
            }
            return item
        }
        func add(_ title: String, _ command: Command?, action: Selector? = nil, enabled: Bool = true) {
            menu.addItem(item(title, command, action: action, enabled: enabled))
        }
        if isRecording {
            add(String(format: L("Stop Recording (%@)"), formatDuration(recordedSeconds)), .record)
            add(isRecordingPaused ? L("Resume Recording") : L("Pause Recording"), .pauseRecording)
            if recordingKind != .audio {
                add(L("Restart Recording"), nil, action: #selector(restartRecording))
                add(overlay?.drawing == true ? L("Stop Drawing") : L("Draw on the Screen"), .drawOnScreen)
            }
            add(L("Cancel Recording"), nil, action: #selector(cancelRecording))
            menu.addItem(.separator())
        }
        add(L("All-in-One Capture"), .allInOne)
        add(L("Capture Area or Window"), .captureRegion)
        add(L("Capture Screen"), .captureScreen)
        if NSScreen.screens.count > 1 { add(L("Capture All Screens"), .captureAllScreens) }
        menu.addItem(windowMenu())
        add(L("Capture Last Area Again"), .captureLastRegion, enabled: s.lastArea != nil)
        add(String(format: L("Capture After a Delay (%d s)"), s.captureDelaySeconds), .captureDelayed)
        add(L("Scrolling Capture"), .scrollingCapture)
        add(L("Capture Web Page…"), nil, action: #selector(openWebCapture))
        menu.addItem(.separator())
        add(L("Grab Text"), .grabText)
        add(L("Grab Text from the Last Area Again"), .repeatTextGrab, enabled: s.lastTextArea != nil)
        add(L("Grab Text from a Picture File…"), nil, action: #selector(grabTextFromFile))
        add(L("Grab Text from the Clipboard's Picture"), nil, action: #selector(grabTextFromClipboard), enabled: clipboardImage() != nil)
        menu.addItem(.separator())
        if !isRecording {
            add(L("Start Recording…"), .record)
            add(L("Record a GIF…"), .recordGIF)
            add(L("Record Sound Only"), .recordAudio)
        }
        add(L("Shrink a Video…"), nil, action: #selector(shrinkVideo))
        add(L("Convert a Video to GIF…"), nil, action: #selector(convertToGIF as () -> Void))
        add(L("Edit a Recording…"), nil, action: #selector(editRecording))
        if !isRecording, history.lastRecording != nil { add(L("Edit the Last Recording"), nil, action: #selector(editLastRecording)) }
        menu.addItem(.separator())
        if s.historyEnabled {
            if s.recentInMenu > 0 { menu.addItem(recentMenu()) }
            add(L("Capture History…"), .showHistory)
        }
        menu.addItem(toolsMenu())
        if uploads.canUpload { menu.addItem(uploadMenu()) }
        add(L("Pin the Last Screenshot"), .pinLast, enabled: history.lastScreenshot != nil)
        add(L("Edit the Last Screenshot"), nil, action: #selector(editLast), enabled: history.lastScreenshot != nil)
        add(L("Edit the Clipboard's Picture"), nil, action: #selector(editClipboard), enabled: clipboardImage() != nil)
        add(L("Open in Editor…"), nil, action: #selector(openInEditor))
        if PinWindow.count > 0 { add(String(format: L("Close All Pins (%d)"), PinWindow.count), nil, action: #selector(closePins)) }
        menu.addItem(.separator())
        add(L("Open Screenshots Folder"), nil, action: #selector(openScreenshots))
        add(L("Open Recordings Folder"), nil, action: #selector(openRecordings))
        menu.addItem(.separator())
        let settings = NSMenuItem(title: L("Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        add(L("Getting Started"), nil, action: #selector(openWelcome))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: String(format: L("Quit %@"), appName), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    /// Capture Window ▸ every window on screen, front to back, by app and title.
    private func windowMenu() -> NSMenuItem {
        let top = NSMenuItem(title: L("Capture Window"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        menuWindows = ScreenGrab.windowsOnScreen()
        if menuWindows.isEmpty {
            let none = NSMenuItem(title: ScreenGrab.hasPermission ? L("No windows") : L("Needs Screen Recording permission"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        for (i, w) in menuWindows.prefix(40).enumerated() {
            let title = w.title.isEmpty ? w.owner : "\(w.owner) — \(w.title.count > 60 ? String(w.title.prefix(60)) + "…" : w.title)"
            let it = NSMenuItem(title: title, action: #selector(captureWindowItem(_:)), keyEquivalent: "")
            it.target = self
            it.tag = i
            sub.addItem(it)
        }
        top.submenu = sub
        return top
    }

    @objc private func captureWindowItem(_ item: NSMenuItem) {
        guard menuWindows.indices.contains(item.tag) else { return }
        let w = menuWindows[item.tag]
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
            let s = model.settings
            freeze(.init(pointer: s.includePointer, hideDesktopIcons: s.hideDesktopIcons)) { [self] frozen in
                let mid = CGPoint(x: w.frame.midX, y: w.frame.midY)
                guard let f = frozen.first(where: { $0.screen.frame.contains(mid) }) ?? frozen.first else { return }
                let local = w.frame.offsetBy(dx: -f.screen.frame.minX, dy: -f.screen.frame.minY)
                    .intersection(CGRect(origin: .zero, size: f.screen.frame.size))
                guard !local.isEmpty else { return }
                deliver(Selection(frozen: f, rect: local, wholeScreen: false, window: w), purpose: .screenshot, app: w.owner)
            }
        }
    }

    /// Recent Captures ▸ the last few, with thumbnails; choosing one copies it again.
    private func recentMenu() -> NSMenuItem {
        let top = NSMenuItem(title: L("Recent Captures"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let items = history.store.items.prefix(model.settings.recentInMenu)
        if items.isEmpty {
            let none = NSMenuItem(title: L("Nothing yet"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        for h in items {
            let title: String
            switch h.kind {
            case .screenshot: title = h.fileURL?.lastPathComponent ?? String(format: L("Screenshot, %d × %d"), h.width, h.height)
            case .recording: title = h.fileURL?.lastPathComponent ?? L("Recording")
            case .text: title = "“" + String(h.text.replacingOccurrences(of: "\n", with: " ").prefix(50)) + "”"
            }
            let it = NSMenuItem(title: title, action: #selector(copyRecent(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = h.id.uuidString
            it.toolTip = h.date.formatted(date: .abbreviated, time: .shortened)
            if let t = h.thumbnail, let img = NSImage(contentsOfFile: t) {
                img.size = CGSize(width: 32, height: 32 * img.size.height / max(img.size.width, 1))
                it.image = img
            } else {
                it.image = NSImage(systemSymbolName: h.kind == .text ? "text.quote" : h.kind == .recording ? "film" : "photo", accessibilityDescription: nil)
            }
            sub.addItem(it)
        }
        top.submenu = sub
        return top
    }

    @objc private func copyRecent(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let id = UUID(uuidString: raw),
              let h = history.store.items.first(where: { $0.id == id }) else { return }
        if history.copy(h) {
            Toast.show(ToastContent(symbol: "doc.on.clipboard", title: L("Copied again"), detail: item.title), seconds: 3)
        } else {
            System.play(.failed)
            Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't copy it"),
                                    detail: L("The file may have been moved or deleted."), isError: true), seconds: 6)
        }
    }

    @objc func openWebCapture() { webCaptureWindow.show() }

    // MARK: Screen and image tools

    lazy var qrWindow: QRWindowController = { let q = QRWindowController(); q.app = self; return q }()
    lazy var imageToolsWindow: ImageToolsWindowController = { let w = ImageToolsWindowController(); w.app = self; return w }()

    /// Tools ▸ Pick a Colour, Measure, recent colours, QR code, Image Tools.
    private func toolsMenu() -> NSMenuItem {
        let top = NSMenuItem(title: L("Tools"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        func add(_ title: String, _ c: Command?, _ sel: Selector?) {
            let it = NSMenuItem(title: title, action: sel ?? #selector(menuCommand(_:)), keyEquivalent: "")
            it.target = self
            if let c {
                it.representedObject = c.rawValue
                if let s = KeyLabel.refreshed(model.settings.shortcut(c)) {
                    it.keyEquivalent = s.keyLabel.count == 1 ? s.keyLabel.lowercased() : ""
                    it.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: s.modifiers)
                }
            }
            sub.addItem(it)
        }
        add(L("Pick a Colour"), .pickColour, nil)
        add(L("Measure"), .measure, nil)
        let recent = model.settings.recentColours
        if !recent.isEmpty {
            let r = NSMenuItem(title: L("Recent Colours"), action: nil, keyEquivalent: "")
            let rs = NSMenu()
            for (i, c) in recent.enumerated() {
                let it = NSMenuItem(title: model.settings.colourFormat.format(c), action: #selector(copyRecentColour(_:)), keyEquivalent: "")
                it.target = self
                it.tag = i
                it.image = c.swatch(16)
                rs.addItem(it)
            }
            r.submenu = rs
            sub.addItem(r)
        }
        sub.addItem(.separator())
        add(L("Make a QR Code…"), nil, #selector(openQR))
        add(L("Image Tools…"), nil, #selector(openImageTools))
        top.submenu = sub
        return top
    }

    @objc func openQR() { qrWindow.show() }
    @objc func openImageTools() { imageToolsWindow.show() }

    @objc private func copyRecentColour(_ item: NSMenuItem) {
        let recent = model.settings.recentColours
        guard recent.indices.contains(item.tag) else { return }
        colourPicked(recent[item.tag], previous: nil)
    }

    func screenTool(_ mode: ScreenToolOverlay.Mode) {
        guard !ScreenToolOverlay.isShowing, !SelectionOverlay.isShowing else { return }
        freeze(.init()) { [self] frozen in
            ScreenToolOverlay.show(frozen: frozen, mode: mode, pixels: model.settings.measureInPixels) { [weak self] r in
                guard let self, let r else { return }
                switch r {
                case let .colour(c, previous): colourPicked(c, previous: previous)
                case let .area(avg, dark, light):
                    colourPicked(avg, previous: nil, extra: String(format: L("Average of the area. Darkest against lightest: %.2f:1 (%@)"),
                                                                   ColourMath.contrast(dark, light), L(ColourMath.rating(ColourMath.contrast(dark, light)))))
                case let .size(s, pixels):
                    model.settings.measureInPixels = pixels
                    let text = "\(Int(s.width.rounded())) × \(Int(s.height.rounded()))"
                    if Clipboard.copyText(text) {
                        Toast.show(ToastContent(symbol: "ruler", title: String(format: L("Copied %@"), text + (pixels ? " px" : " pt")), detail: ""), seconds: 3)
                    }
                }
            }
        }
    }

    /// Copies a picked colour in the chosen format and keeps it in Recent Colours.
    func colourPicked(_ c: RGBA, previous: RGBA?, extra: String? = nil) {
        let f = model.settings.colourFormat
        let text = f.format(c)
        var recent = model.settings.recentColours.filter { $0 != c }
        recent.insert(c, at: 0)
        model.settings.recentColours = Array(recent.prefix(12))
        guard Clipboard.copyText(text) else {
            System.play(.failed)
            return Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't copy the colour"), detail: text, isError: true), seconds: 5)
        }
        var lines: [String] = []
        if let previous {
            let ratio = ColourMath.contrast(previous, c)
            lines.append(String(format: L("Contrast with %@: %.2f:1 (%@)"), ColourFormat.hex.format(previous), ratio, L(ColourMath.rating(ratio))))
        }
        if let extra { lines.append(extra) }
        let alternatives = [ColourFormat.hex, .rgb, .hsl, .swiftUI].filter { $0 != f }.prefix(2)
        Toast.show(ToastContent(image: c.swatch(), title: String(format: L("Copied %@"), text), detail: lines.joined(separator: "\n"),
                                actions: alternatives.map { alt in (L("Copy ") + alt.title, { Clipboard.copyText(alt.format(c)) }) }),
                   seconds: max(4, model.settings.previewSeconds))
    }

    // MARK: Editor

    @objc func editLast() {
        guard let f = history.lastScreenshot?.fileURL else { return }
        EditorWindowController.open(file: f, app: self)
    }

    func clipboardImage() -> CGImage? {
        guard let img = NSImage(pasteboard: System.pasteboard) else { return nil }
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    @objc func editClipboard() {
        guard let img = clipboardImage() else {
            Toast.show(ToastContent(symbol: "photo", title: L("No picture on the clipboard"), detail: "", isError: true), seconds: 4)
            return
        }
        EditorWindowController.open(image: img, scale: NSScreen.main?.backingScaleFactor ?? 2, source: nil, app: self)
    }

    @objc func openInEditor() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .gwcapture]
        panel.allowsMultipleSelection = true
        panel.directoryURL = expandedFolder(model.settings.screenshotFolder)
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { EditorWindowController.open(file: url, app: self) }
    }
    @objc func closePins() { PinWindow.closeAll() }

    @objc private func menuCommand(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let c = Command(rawValue: raw) else { return }
        run(c, fromMenu: true)
    }

    @objc func openScreenshots() { openFolder(model.settings.screenshotFolder) }
    @objc func openRecordings() { openFolder(model.settings.recordingFolder) }
    @objc func openSettings() { settingsWindow.show() }
    @objc func openWelcome() { welcomeWindow.show() }

    private func openFolder(_ path: String) {
        let url = expandedFolder(path)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        System.open(url)
    }

    // MARK: Launch at login

    /// Registers the app as a login item, so the shortcuts work after every restart. Only from /Applications (a
    /// copy anywhere else would register a path that may move).
    var canLaunchAtLogin: Bool { Bundle.main.bundlePath.hasPrefix("/Applications/") }

    func applyLaunchAtLogin() {
        guard !System.selfTest, canLaunchAtLogin else { return }
        let service = SMAppService.mainApp
        if model.settings.launchAtLogin, service.status != .enabled { try? service.register() }
        if !model.settings.launchAtLogin, service.status == .enabled { try? service.unregister() }
    }
}
