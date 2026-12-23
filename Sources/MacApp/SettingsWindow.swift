import AppKit
import CaptureCore
import SwiftUI

/// Settings: one window with tabs. Fixed width; each page scrolls when the screen is too short for it.
final class SettingsWindowController {
    private var window: NSWindow?
    let controller: AppController
    init(controller: AppController) { self.controller = controller }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 520),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = String(format: L("%@ Settings"), appName)
            w.contentView = NSHostingView(rootView: SettingsView(controller: controller, model: controller.model))
            w.contentMinSize = CGSize(width: 600, height: 360)
            w.contentMaxSize = CGSize(width: 600, height: 2000)
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    let controller: AppController
    @ObservedObject var model: AppModel
    @State var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            page { ScreenshotsPane(model: model) }.tabItem { Label(L("Screenshots"), systemImage: "camera.viewfinder") }.tag(0)
            page { TextPane(model: model) }.tabItem { Label(L("Grab Text"), systemImage: "text.viewfinder") }.tag(1)
            page { RecordingPane(model: model) }.tabItem { Label(L("Recording"), systemImage: "record.circle") }.tag(2)
            page { HistoryPane(model: model, controller: controller) }.tabItem { Label(L("History"), systemImage: "clock") }.tag(5)
            page { ShortcutsPane(model: model, controller: controller) }.tabItem { Label(L("Shortcuts"), systemImage: "keyboard") }.tag(3)
            page { UploadsPane(model: model, controller: controller) }.tabItem { Label(L("Uploads"), systemImage: "icloud.and.arrow.up") }.tag(7)
            page { AutomationPane(model: model) }.tabItem { Label(L("Automation"), systemImage: "gearshape.2") }.tag(6)
            page { GeneralPane(model: model, controller: controller) }.tabItem { Label(L("General"), systemImage: "gearshape") }.tag(4)
        }
        .padding(12)
        .frame(minWidth: 600, maxWidth: 600, minHeight: 360)
    }

    private func page<V: View>(@ViewBuilder _ v: () -> V) -> some View {
        ScrollView { v().padding(16).frame(maxWidth: .infinity, alignment: .leading) }
    }
}

/// A titled group of settings.
struct Section2<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 14)
    }
}

struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct FolderField: View {
    @Binding var path: String
    var body: some View {
        HStack {
            Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .controlBackgroundColor)))
            Button(L("Choose…")) {
                let p = NSOpenPanel()
                p.canChooseDirectories = true
                p.canChooseFiles = false
                p.canCreateDirectories = true
                p.directoryURL = expandedFolder(path)
                if p.runModal() == .OK, let url = p.url { path = (url.path as NSString).abbreviatingWithTildeInPath }
            }
            Button(L("Open")) {
                let url = expandedFolder(path)
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                System.open(url)
            }
        }
    }
}

struct NameField: View {
    @Binding var pattern: String
    let sampleApp: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("", text: $pattern).textFieldStyle(.roundedBorder)
            Hint(String(format: L("Example: %@. You can use %@."), FileNaming.name(pattern: pattern, app: sampleApp, random: { "k3x9qa" }),
                        FileNaming.tokens.joined(separator: " ")))
        }
    }
}

struct ScreenshotsPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Section2(L("After each screenshot")) {
            Toggle(L("Copy it to the clipboard"), isOn: $model.settings.copyScreenshot)
            Picker(L("The clipboard gets"), selection: $model.settings.clipboardContent) {
                Text(L("The picture")).tag(ClipboardContent.image)
                Text(L("The file")).tag(ClipboardContent.file)
                Text(L("Both")).tag(ClipboardContent.both)
            }
            .disabled(!model.settings.copyScreenshot)
            .padding(.leading, 20)
            .frame(maxWidth: 360)
            Toggle(L("Save it to a file"), isOn: $model.settings.saveScreenshot)
            Toggle(L("Open it in the editor first (copy and save when you click Done)"), isOn: $model.settings.openEditorAfterCapture)
            Toggle(L("Play the shutter sound"), isOn: $model.settings.playSound)
            HStack {
                Toggle(L("Show a preview in the corner for"), isOn: $model.settings.showPreview)
                Stepper(value: $model.settings.previewSeconds, in: 2...30, step: 1) {
                    Text(String(format: L("%d seconds"), Int(model.settings.previewSeconds)))
                }.disabled(!model.settings.showPreview)
            }
            Hint(L("The clipboard is ready the moment you let go; the file is written alongside. Drag the preview into any app, or click it to open the file."))
        }
        Section2(L("Before copying and saving")) {
            Toggle(L("Hide sensitive information"), isOn: $model.settings.autoRedact)
            if model.settings.autoRedact {
                ForEach(SensitiveText.Kind.allCases, id: \.self) { k in
                    Toggle(L(k.title), isOn: Binding(
                        get: { model.settings.redactKinds.contains(k) },
                        set: { on in
                            if on { model.settings.redactKinds.append(k) } else { model.settings.redactKinds.removeAll { $0 == k } }
                        })).padding(.leading, 20)
                }
                Picker(L("Cover them with"), selection: $model.settings.redactStyle) {
                    Text(L("Pixelate")).tag(AnnotationKind.pixelate)
                    Text(L("Blur")).tag(AnnotationKind.blur)
                    Text(L("A solid bar")).tag(AnnotationKind.redact)
                }.frame(maxWidth: 300).padding(.leading, 20)
                Hint(L("The text is read on this Mac first, which adds a moment. If it can't be read, the screenshot isn't copied and you're asked to check it. Finding things is approximate: look before you share."))
            }
            Toggle(L("Put every screenshot on a background"), isOn: $model.settings.beautifyEveryCapture)
            if model.settings.beautifyEveryCapture {
                Hint(L("Uses the background last set in the editor's Beautify panel (✨)."))
            }
        }
        Section2(L("Files")) {
            FolderField(path: $model.settings.screenshotFolder)
            NameField(pattern: $model.settings.screenshotName, sampleApp: "Safari")
            Picker(L("Format"), selection: $model.settings.imageFormat) {
                ForEach(ImageFormat.allCases, id: \.self) { Text($0.title).tag($0) }
            }.frame(maxWidth: 260)
            if model.settings.imageFormat != .png {
                HStack {
                    Text(L("Quality"))
                    Slider(value: $model.settings.jpegQuality, in: 0.4...1).frame(maxWidth: 200)
                    Text("\(Int(model.settings.jpegQuality * 100))%").monospacedDigit()
                }
            }
            Toggle(L("Save at the screen's point size (half the pixels on Retina screens)"), isOn: $model.settings.saveAtPointSize)
        }
        Section2(L("Choosing an area")) {
            Toggle(L("Show a magnifier next to the pointer"), isOn: $model.settings.showMagnifier)
            Toggle(L("Snap to window edges"), isOn: $model.settings.snapToWindows)
            Hint(L("Drag for an area (hold ⇧ for a square), click a window to take just that window, press Space for the whole screen, Esc to cancel. In All-in-One, adjust the area with its handles or the arrow keys, then choose what to do from the bar under it."))
        }
        Section2(L("Windows and screens")) {
            Picker(L("A clicked window is captured"), selection: $model.settings.windowCapture) {
                Text(L("On its own, with its shadow")).tag(WindowCaptureStyle.withShadow)
                Text(L("On its own, without a shadow")).tag(WindowCaptureStyle.noShadow)
                Text(L("As seen on screen")).tag(WindowCaptureStyle.asSeen)
            }.frame(maxWidth: 440)
            Hint(L("“On its own” leaves out anything in front of the window. “As seen” takes exactly what was on screen."))
            Toggle(L("Include the pointer"), isOn: $model.settings.includePointer)
            Toggle(L("Hide desktop icons"), isOn: $model.settings.hideDesktopIcons)
            Toggle(L("Leave out the strip beside the camera (screens with a notch)"), isOn: $model.settings.cropNotch)
            Picker(L("Capture After a Delay waits"), selection: $model.settings.captureDelaySeconds) {
                ForEach([2, 3, 5, 10, 15, 30], id: \.self) { Text(String(format: L("%d seconds"), $0)).tag($0) }
            }.frame(maxWidth: 320)
        }
        MacScreenshotsSection(model: model)
    }
}

/// Help with macOS's own ⌘⇧3/⌘⇧4 screenshots.
struct MacScreenshotsSection: View {
    @ObservedObject var model: AppModel
    @State private var thumbnail = MacScreenshotSettings.showsThumbnail
    var body: some View {
        Section2(L("Screenshots taken with macOS's keys")) {
            Toggle(L("Copy them to the clipboard as soon as they're saved"), isOn: $model.settings.copySystemScreenshots)
            Hint(String(format: L("Watches %@, where macOS saves them, while this app is open. The clipboard gets what you chose above."),
                        MacScreenshotSettings.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")))
            Toggle(L("Show macOS's floating thumbnail"), isOn: Binding(
                get: { thumbnail },
                set: { thumbnail = $0; MacScreenshotSettings.setShowsThumbnail($0) }))
            Hint(L("While the thumbnail shows, macOS holds the file back for about five seconds. Switch it off and the file (and the clipboard) is ready at once."))
        }
    }
}

struct HistoryPane: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    @State private var confirmClear = false
    var body: some View {
        Section2(L("Capture history")) {
            Toggle(L("Keep a history of screenshots, recordings and text grabs"), isOn: $model.settings.historyEnabled)
            Group {
                Toggle(L("Make the words in screenshots searchable"), isOn: $model.settings.historyIndexText)
                Picker(L("Keep captures for"), selection: $model.settings.historyKeepDays) {
                    Text(L("Ever")).tag(0)
                    ForEach([1, 7, 30, 90, 365], id: \.self) { Text(String(format: $0 == 1 ? L("%d day") : L("%d days"), $0)).tag($0) }
                }.frame(maxWidth: 300)
                Picker(L("At most"), selection: $model.settings.historyMaxItems) {
                    ForEach([100, 500, 1000, 5000], id: \.self) { Text(String(format: L("%d captures"), $0)).tag($0) }
                }.frame(maxWidth: 300)
                Stepper(value: $model.settings.recentInMenu, in: 0...20) {
                    Text(model.settings.recentInMenu == 0 ? L("No recent captures in the menu")
                         : String(format: L("%d recent captures in the menu"), model.settings.recentInMenu))
                }
                Hint(L("Favourites are always kept. Removing a capture from the history only moves your own saved file to the Trash if you choose Move File to Trash."))
            }.disabled(!model.settings.historyEnabled)
            HStack {
                Button(L("Show History…")) { controller.showHistory() }
                Button(L("Open History Folder")) { System.open(controller.history.folder) }
                Spacer()
                Button(L("Clear History…")) { confirmClear = true }
            }
        }
        .confirmationDialog(L("Clear the whole history?"), isPresented: $confirmClear) {
            Button(L("Clear History"), role: .destructive) { controller.history.clearAll() }
        } message: {
            Text(L("Your saved screenshot and recording files are kept; only the history and its own copies are removed."))
        }
    }
}

struct TextPane: View {
    @ObservedObject var model: AppModel
    static let languages: [(String, String)] = [
        ("en-US", "English"), ("fr-FR", "French"), ("de-DE", "German"), ("es-ES", "Spanish"), ("it-IT", "Italian"),
        ("pt-BR", "Portuguese"), ("nl-NL", "Dutch"), ("zh-Hans", "Chinese (Simplified)"), ("zh-Hant", "Chinese (Traditional)"),
        ("ja-JP", "Japanese"), ("ko-KR", "Korean"), ("ru-RU", "Russian"), ("uk-UA", "Ukrainian"), ("ar-SA", "Arabic"),
        ("tr-TR", "Turkish"), ("vi-VT", "Vietnamese"), ("th-TH", "Thai"), ("id-ID", "Indonesian"), ("ms-MY", "Malay"),
        ("pl-PL", "Polish"), ("cs-CZ", "Czech"), ("sv-SE", "Swedish"), ("da-DK", "Danish"), ("no-NO", "Norwegian"),
    ]
    var body: some View {
        Section2(L("Grab Text")) {
            Hint(L("Choose an area and its text goes straight to the clipboard, read on this Mac with no internet. If no text is found you're told, and the clipboard is left as it was."))
            Picker(L("Lines"), selection: Binding(get: { model.settings.textLines }, set: { v in
                model.settings.textOneLine = v == .oneLine
                model.settings.textKeepLineBreaks = v == .keep
            })) {
                ForEach(TextLines.allCases, id: \.self) { Text(L($0.title)).tag($0) }
            }.frame(maxWidth: 380)
            Hint(L("Joining puts each paragraph's lines together and mends words split by a hyphen at a line end. The notice has a button to switch for one grab."))
            Toggle(L("Also read QR codes and barcodes"), isOn: $model.settings.textReadCodes)
            if model.settings.textReadCodes {
                Toggle(L("Open a link from a QR code at once"), isOn: $model.settings.textOpenCodeLinks).padding(.leading, 18)
            }
            Toggle(L("Show what was copied in the corner"), isOn: $model.settings.textShowPreview)
        }
        Section2(L("What is copied")) {
            Picker(L("Copy as"), selection: $model.settings.textCopyFormat) {
                ForEach(TextCopyFormat.allCases, id: \.self) { Text(L($0.title)).tag($0) }
            }.frame(maxWidth: 360)
            if model.settings.textCopyFormat == .json {
                Hint(L("Each line with its place in the picture (pixels from the top left), and any code contents. For scripts and developers."))
            } else {
                HStack {
                    Text(L("Template"))
                    TextField(L("{text}"), text: $model.settings.textTemplate).frame(maxWidth: 300)
                }
                Hint(L("Wraps what is copied. {text} is the text; {date} and {time} are now. Example: “> {text}” copies a quote.")
                     + (model.settings.textTemplate.isEmpty ? "" : " " + String(format: L("“Hello” would be copied as: %@"),
                        TextOutput.applying(template: model.settings.textTemplate, to: "Hello").replacingOccurrences(of: "\n", with: "⏎"))))
            }
            Picker(L("Button in the notice"), selection: $model.settings.textServiceButton) {
                Text(L("None")).tag("")
                ForEach(model.settings.webServices, id: \.self) { Text($0.name).tag($0.name) }
            }.frame(maxWidth: 360)
            Hint(L("Sends the text to a web page (translate or search) in your browser, only when you click it."))
        }
        Section2(L("Words to prefer")) {
            TextField(L("Names, product words, jargon (separated by commas)"), text: Binding(
                get: { model.settings.textCustomWords.joined(separator: ", ") },
                set: { model.settings.textCustomWords = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }))
                .frame(maxWidth: 460)
            Hint(L("Helps recognition read unusual words correctly (used by languages that support it)."))
        }
        Section2(L("Languages")) {
            Toggle(L("Detect the language automatically"), isOn: Binding(
                get: { model.settings.textLanguages.isEmpty },
                set: { model.settings.textLanguages = $0 ? [] : ["en-US"] }))
            if !model.settings.textLanguages.isEmpty {
                Hint(L("Read these languages, in this order of preference:"))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(Self.languages, id: \.0) { code, name in
                        Toggle(name, isOn: Binding(
                            get: { model.settings.textLanguages.contains(code) },
                            set: { on in
                                if on { model.settings.textLanguages.append(code) }
                                else if model.settings.textLanguages.count > 1 { model.settings.textLanguages.removeAll { $0 == code } }
                            }))
                    }
                }
            }
        }
    }
}

struct RecordingPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Section2(L("Size and quality")) {
            Picker(L("Recording setting"), selection: $model.settings.recordingPreset) {
                ForEach(RecordingPreset.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            Hint(model.settings.recordingPreset.detail)
            if model.settings.recordingPreset == .custom {
                Picker(L("Codec"), selection: $model.settings.customCodec) {
                    ForEach(VideoCodec.allCases, id: \.self) { Text($0.title).tag($0) }
                }.frame(maxWidth: 380)
                HStack {
                    Text(L("Quality"))
                    Slider(value: $model.settings.customQuality, in: 0.4...0.95, step: 0.01).frame(maxWidth: 220)
                    Text(String(format: "%.2f", model.settings.customQuality)).monospacedDigit()
                }
                Picker(L("Frames a second"), selection: $model.settings.customFPS) {
                    ForEach([10, 15, 24, 30, 60], id: \.self) { Text("\($0)").tag($0) }
                }.frame(maxWidth: 260)
                Toggle(L("Record every Retina pixel"), isOn: $model.settings.customRetina)
            }
            let e = model.settings.encoding
            Hint(String(format: L("About %@ a minute for typical screen work on a laptop screen (much less while the screen is still, more for video). macOS's own recorder uses about 200 MB a minute."),
                        formatBytes(Int64(e.estimatedMBPerMinute() * 1_000_000))))
            Picker(L("File type"), selection: $model.settings.container) {
                Text(L("MP4 (best for sharing)")).tag(VideoContainer.mp4)
                Text(L("MOV (ready the moment you stop, however long)")).tag(VideoContainer.mov)
            }.frame(maxWidth: 440)
            Hint(L("Either way, a recording cut short by a crash or a power cut is recovered the next time the app starts."))
        }
        Section2(L("While recording")) {
            Toggle(L("Record the Mac's sound"), isOn: $model.settings.recordSystemAudio)
            Toggle(L("Record the microphone"), isOn: $model.settings.recordMicrophone)
            Toggle(L("Show the pointer"), isOn: $model.settings.showCursor)
            Picker(L("Countdown before starting"), selection: $model.settings.countdownSeconds) {
                Text(L("None")).tag(0)
                ForEach([1, 2, 3, 5], id: \.self) { Text(String(format: L("%d seconds"), $0)).tag($0) }
            }.frame(maxWidth: 300)
            Hint(L("Stop with the same shortcut, or by clicking the red timer in the menu bar. Right-click it to pause, restart, cancel or draw on the screen."))
            Picker(L("Stop on its own after"), selection: $model.settings.maxRecordingMinutes) {
                Text(L("No limit")).tag(0)
                ForEach([1, 5, 10, 15, 30, 60, 120], id: \.self) { Text(String(format: L("%d minutes"), $0)).tag($0) }
            }.frame(maxWidth: 300)
            Hint(L("Recording also stops safely, keeping everything recorded, if the disk is about to fill up."))
        }
        Section2(L("Shown in the recording")) {
            Toggle(L("Camera in a bubble"), isOn: $model.settings.showCamera)
            if model.settings.showCamera {
                HStack {
                    Picker(L("Shape"), selection: $model.settings.cameraShape) {
                        Text(L("Circle")).tag("circle")
                        Text(L("Rounded square")).tag("square")
                    }.frame(maxWidth: 240)
                    Picker(L("Size"), selection: $model.settings.cameraSize) {
                        Text(L("Small")).tag(140.0)
                        Text(L("Medium")).tag(180.0)
                        Text(L("Large")).tag(260.0)
                    }.frame(maxWidth: 200)
                }
                Hint(L("Drag the bubble anywhere while recording."))
            }
            Toggle(L("Ripples where you click"), isOn: $model.settings.showClicks)
            Toggle(L("A halo around the pointer"), isOn: $model.settings.highlightPointer)
            Toggle(L("The keys you press"), isOn: $model.settings.showKeys)
            if model.settings.showKeys && !RecordingOverlay.canSeeKeys {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(L("Needs Accessibility permission.")).font(.callout)
                    Button(L("Open Settings")) { System.open(.accessibility) }.controlSize(.small)
                }
            }
            Picker(L("Drawing on the screen fades after"), selection: $model.settings.drawFadeSeconds) {
                Text(L("Never (C clears)")).tag(0.0)
                ForEach([2.0, 3.0, 5.0, 10.0], id: \.self) { Text(String(format: L("%d seconds"), Int($0))).tag($0) }
            }.frame(maxWidth: 360)
        }
        Section2(L("GIFs")) {
            Picker(L("Frames a second"), selection: $model.settings.gif.fps) {
                ForEach([5, 8, 10, 12, 15, 20, 25], id: \.self) { Text("\($0)").tag($0) }
            }.frame(maxWidth: 260)
            Picker(L("Widest side"), selection: $model.settings.gif.maxWidth) {
                ForEach([480, 640, 800, 1024, 1280], id: \.self) { Text(String(format: L("%d pixels"), $0)).tag($0) }
                Text(L("As recorded")).tag(0)
            }.frame(maxWidth: 300)
            Hint(L("Used by Record a GIF and by Convert a Video to GIF. GIFs have no sound and grow quickly: keep them short."))
        }
        Section2(L("After recording")) {
            Toggle(L("Copy the file to the clipboard (paste it into a chat or email)"), isOn: $model.settings.copyRecording)
            Toggle(L("Show a preview in the corner"), isOn: $model.settings.showRecordingPreview)
            Toggle(L("Open it in the recording editor (trim, zoom on clicks, background)"), isOn: $model.settings.openRecordingEditor)
            FolderField(path: $model.settings.recordingFolder)
            NameField(pattern: $model.settings.recordingName, sampleApp: "Keynote")
        }
    }
}

struct AutomationPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Section2(L("Commands from other apps")) {
            Toggle(L("Let other apps, scripts and Shortcuts control Grabwell Capture"), isOn: $model.settings.allowURLCommands)
            Hint(L("They send a grabwell-capture:// address. In Terminal: open \"grabwell-capture://capture/area\". In the Shortcuts app: the Open URLs action. A web page can only send one after your browser asks you."))
            if model.settings.allowURLCommands {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    ForEach(URLCommand.reference, id: \.0) { path, what in
                        GridRow {
                            Text(URLCommand.scheme + "://" + path).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            Text(L(what)).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                Button(L("Copy the List")) {
                    Clipboard.copyText(URLCommand.reference.map { URLCommand.scheme + "://" + $0.0 + "  — " + $0.1 }.joined(separator: "\n"))
                }
            }
        }
        Section2(L("Open With")) {
            Hint(L("Apps offered in Open With (in the editor and the history), for example an image editor or an uploader."))
            ForEach(model.settings.openWithApps, id: \.self) { path in
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 18, height: 18)
                    Text(FileManager.default.displayName(atPath: path))
                    Spacer()
                    Button(L("Remove")) {
                        model.settings.openWithApps.removeAll { $0 == path }
                        if model.settings.afterCaptureOpenWith == path { model.settings.afterCaptureOpenWith = "" }
                    }.controlSize(.small)
                }.frame(maxWidth: 460)
            }
            Button(L("Add an App…")) {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.applicationBundle]
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                panel.prompt = L("Add")
                if panel.runModal() == .OK, let u = panel.url, !model.settings.openWithApps.contains(u.path) {
                    model.settings.openWithApps.append(u.path)
                }
            }
            Picker(L("Also open each saved screenshot in"), selection: $model.settings.afterCaptureOpenWith) {
                Text(L("Nothing")).tag("")
                ForEach(model.settings.openWithApps, id: \.self) { Text(FileManager.default.displayName(atPath: $0)).tag($0) }
            }.frame(maxWidth: 460).disabled(model.settings.openWithApps.isEmpty)
        }
    }
}

struct ShortcutsPane: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    var body: some View {
        Section2(L("Global shortcuts")) {
            Hint(L("These work from any app."))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(Command.allCases, id: \.self) { c in
                    GridRow {
                        HStack(spacing: 4) {
                            Text(L(c.title))
                            if let problem = controller.hotKeyProblems[c] {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                    .help(problem == .taken ? L("Another app already uses this shortcut, so it doesn't work here. Choose another.")
                                                            : L("macOS didn't accept this shortcut. Choose another."))
                            }
                        }
                        ShortcutField(shortcut: Binding(
                            get: { model.settings.shortcut(c) },
                            set: { model.settings.shortcuts[c.rawValue] = $0 }
                        ), check: { s in
                            if model.settings.shortcuts.contains(where: { $0.key != c.rawValue && $0.value.keyCode == s.keyCode && $0.value.modifiers == s.modifiers }) {
                                return L("Already used by another command here.")
                            }
                            return HotKey.isTaken(s) ? L("Another app or macOS may already use this shortcut.") : nil
                        })
                    }
                }
            }
            Button(L("Restore Defaults")) {
                model.settings.shortcuts = Settings().shortcuts
            }
        }
        Section2(L("Using ⌘⇧3, ⌘⇧4 and ⌘⇧5")) {
            let keys = MacScreenshotSettings.systemKeys
            Text(keys.map { "\($0.0) " + ($0.1 ? L("on") : L("off")) }.joined(separator: " · "))
                .font(.callout).foregroundStyle(.secondary)
            Hint(L("To use macOS's own screenshot keys for this app, first switch them off in System Settings › Keyboard › Keyboard Shortcuts › Screenshots, then record them here. Or keep them and switch on “Copy them to the clipboard” under Screenshots."))
            Button(L("Open Keyboard Shortcuts…")) { System.open(.keyboardShortcuts) }
        }
    }
}

struct GeneralPane: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    var body: some View {
        Section2(L("Startup")) {
            Toggle(L("Open at login, so the shortcuts always work"), isOn: $model.settings.launchAtLogin)
                .disabled(!controller.canLaunchAtLogin)
            if !controller.canLaunchAtLogin {
                Hint(L("Move the app to the Applications folder to open it at login."))
            }
        }
        Section2(L("Pick a Colour")) {
            Picker(L("Copy colours as"), selection: $model.settings.colourFormat) {
                ForEach(ColourFormat.allCases, id: \.self) { Text($0.title).tag($0) }
            }.frame(maxWidth: 360)
            Hint(String(format: L("Example: %@"), model.settings.colourFormat.format(RGBA(0.13, 0.55, 0.95))))
        }
        Section2(L("Menu bar icon")) {
            Picker(L("Clicking the icon"), selection: $model.settings.statusClick) {
                Text(L("Shows the menu")).tag(StatusClick.menu)
                Text(L("Captures an area")).tag(StatusClick.captureArea)
                Text(L("Starts All-in-One")).tag(StatusClick.allInOne)
                Text(L("Grabs text")).tag(StatusClick.grabText)
            }.frame(maxWidth: 360)
            Hint(L("Right-click (or Control-click) always shows the menu. While recording, a click stops the recording."))
        }
        Section2(L("Permissions")) {
            PermissionRow()
        }
        Section2(L("About")) {
            Text("\(appName) \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
            Hint(L("Free. Screenshots, recordings and text never leave this Mac."))
        }
    }
}

/// Screen Recording permission: its state and the way to fix it.
struct PermissionRow: View {
    @State private var granted = ScreenGrab.hasPermission
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(granted ? Color.green : Color.orange)
                Text(granted ? L("Screen Recording is allowed.") : L("Screen Recording isn't allowed yet."))
                Spacer()
                if !granted {
                    Button(L("Allow…")) { ScreenGrab.requestPermission(); System.open(.screenRecording) }
                }
            }
            if !granted {
                Hint(String(format: L("In System Settings › Privacy & Security › Screen & System Audio Recording, switch on %@. macOS may ask you to quit and reopen it."), appName))
            }
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in granted = ScreenGrab.hasPermission }
    }
}
