import AppKit
import CaptureCore
import SwiftUI

/// The capture history: a grid of every screenshot, recording and text grab, searchable by name, app and the words
/// in or of each capture. Resizable; the grid scrolls; the window keeps a minimum size where every control fits.
final class HistoryWindowController {
    private var window: NSWindow?
    let controller: AppController
    init(controller: AppController) { self.controller = controller }

    func show() {
        if System.selfTest { return System.record("history window") }
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 820, height: 560),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = L("Capture History")
            w.contentView = NSHostingView(rootView: HistoryView(controller: controller, keeper: controller.history))
            w.contentMinSize = CGSize(width: 560, height: 380)
            w.setFrameAutosaveName("HistoryWindow")
            w.isReleasedWhenClosed = false
            if !w.setFrameUsingName("HistoryWindow") { w.center() }
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct HistoryView: View {
    let controller: AppController
    @ObservedObject var keeper: HistoryKeeper
    @State private var query = ""
    @State private var filter = HistoryFilter.all
    @State private var selection: Set<UUID> = []
    @State private var confirmClear = false

    private var items: [HistoryItem] { keeper.store.search(query, filter: filter) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField(L("Search names, apps and the text in captures"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 200)
                Picker("", selection: $filter) {
                    Text(L("All")).tag(HistoryFilter.all)
                    Text(L("Screenshots")).tag(HistoryFilter.screenshots)
                    Text(L("Recordings")).tag(HistoryFilter.recordings)
                    Text(L("Text")).tag(HistoryFilter.text)
                    Text(L("Favourites")).tag(HistoryFilter.favourites)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(10)
            Divider()
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 36)).foregroundStyle(.secondary)
                    Text(keeper.store.items.isEmpty ? L("Your captures will appear here.") : L("Nothing matches."))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                        ForEach(items) { item in
                            HistoryCell(item: item, selected: selection.contains(item.id))
                                .onTapGesture(count: 2) { open(item) }
                                .onTapGesture {
                                    if NSEvent.modifierFlags.contains(.command) {
                                        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
                                    } else { selection = [item.id] }
                                }
                                .onDrag { item.fileURL.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider(object: item.text as NSString) }
                                .contextMenu { menu(for: item) }
                        }
                    }
                    .padding(12)
                }
            }
            Divider()
            HStack {
                let s = keeper.store.stats
                Text(String(format: L("%d screenshots · %d recordings (%@) · %d text grabs · %@"),
                            s.screenshots, s.recordings, formatDuration(s.recordedSeconds), s.texts, formatBytes(s.bytes)))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button(L("Import Folder…")) { importFolder() }
                Button(L("Clear History…")) { confirmClear = true }
                    .disabled(keeper.store.items.isEmpty)
            }
            .padding(10)
        }
        .frame(minWidth: 560, minHeight: 380)
        .alert(L("Clear the history?"), isPresented: $confirmClear) {
            Button(L("Clear"), role: .destructive) { keeper.clearAll(); selection = [] }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Favourites are kept. Your saved files stay where they are; only the history and the app's own copies are removed."))
        }
    }

    @ViewBuilder private func menu(for item: HistoryItem) -> some View {
        Button(L("Copy")) { copy(item) }
        if item.kind == .screenshot { Button(L("Edit…")) { if let f = item.fileURL { EditorWindowController.open(file: f, app: controller) } } }
        if let f = item.fileURL, !controller.model.settings.openWithApps.isEmpty {
            Menu(L("Open With")) {
                ForEach(controller.model.settings.openWithApps, id: \.self) { path in
                    Button(FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")) {
                        System.open([f], with: URL(fileURLWithPath: path))
                    }
                }
            }
        }
        if item.kind == .recording, let f = item.fileURL, RecordingEditorWindowController.canEdit(f) {
            Button(L("Edit Recording…")) { RecordingEditorWindowController.open(f, app: controller) }
        }
        if item.fileURL != nil || item.kind == .text, controller.uploads.canUpload {
            Button(item.link == nil ? L("Upload") : L("Upload Again")) { controller.upload(item) }
        }
        if let link = item.link {
            Button(L("Copy Link")) { Clipboard.copyText(link) }
            Button(L("Open Link")) { if let u = URL(string: link) { System.open(u) } }
            if item.kind == .screenshot, let lens = ImageSearch.lens(link) { Button(L("Search the Picture on the Web")) { System.open(lens) } }
            if let d = item.deletionLink, let u = URL(string: d) { Button(L("Delete from the Service…")) { System.open(u) } }
        }
        if let f = item.fileURL { ShareLink(L("Share…"), item: f) }
        if item.kind == .screenshot { Button(L("Pin to Screen")) { if let img = keeper.loadImage(item) { PinWindow.pin(img, scale: 2) } } }
        if item.fileURL != nil {
            Button(L("Open")) { open(item) }
            Button(L("Show in Finder")) { item.fileURL.map(System.reveal) }
        }
        Button(item.favourite ? L("Remove from Favourites") : L("Add to Favourites")) { keeper.toggleFavourite(item.id) }
        Divider()
        Button(L("Remove from History")) { keeper.remove(targets(item), deleteFiles: false); selection = [] }
        if item.fileURL != nil && !item.ownsFile {
            Button(L("Move File to Trash")) { keeper.remove(targets(item), deleteFiles: true); selection = [] }
        }
    }

    private func targets(_ item: HistoryItem) -> Set<UUID> { selection.contains(item.id) ? selection : [item.id] }

    private func copy(_ item: HistoryItem) {
        let ok = keeper.copy(item)
        Toast.show(ToastContent(symbol: ok ? "doc.on.clipboard" : "exclamationmark.triangle", title: ok ? L("Copied again") : L("Couldn't copy"),
                                detail: ok ? item.title : L("The file may have been moved or deleted."), isError: !ok), seconds: 3)
    }

    private func open(_ item: HistoryItem) {
        if let f = item.fileURL { System.open(f) } else { copy(item) }
    }

    private func importFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.message = L("Choose a folder of screenshots or recordings to add to the history. The files stay where they are.")
        guard p.runModal() == .OK, let url = p.url else { return }
        let n = keeper.importFolder(url)
        Toast.show(ToastContent(symbol: "tray.and.arrow.down", title: String(format: L("Added %d items"), n), detail: url.lastPathComponent), seconds: 4)
    }
}

private struct HistoryCell: View {
    let item: HistoryItem
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1))
                if let t = item.thumbnail, let img = NSImage(contentsOfFile: t) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).padding(4)
                } else if item.kind == .text {
                    Text(item.text).font(.caption).lineLimit(6).padding(8).frame(maxWidth: .infinity, alignment: .topLeading)
                } else {
                    Image(systemName: item.kind == .recording ? "film" : "photo").font(.largeTitle).foregroundStyle(.secondary)
                }
                if item.favourite {
                    Image(systemName: "star.fill").foregroundStyle(.yellow).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(6)
                }
            }
            .frame(height: 110)
            HStack(spacing: 4) {
                Image(systemName: item.kind == .recording ? "film" : item.kind == .text ? "text.viewfinder" : "camera.viewfinder")
                    .font(.caption).foregroundStyle(.secondary)
                Text(item.title).font(.caption).lineLimit(1).truncationMode(.middle)
            }
            Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.18) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.5))
        .contentShape(Rectangle())
    }

    private var detail: String {
        var parts = [item.date.formatted(date: .abbreviated, time: .shortened)]
        if item.kind == .recording && item.seconds > 0 { parts.append(formatDuration(item.seconds)) }
        if item.bytes > 0 { parts.append(formatBytes(item.bytes)) }
        return parts.joined(separator: " · ")
    }
}
