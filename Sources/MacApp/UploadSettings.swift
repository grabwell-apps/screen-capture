import AppKit
import CaptureCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Uploads. Nothing is uploaded until a destination is chosen here.
struct UploadsPane: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    @State private var uploaders: [CustomUploader] = []
    @State private var editing: CustomUploader?
    @State private var testResult = ""
    @State private var testing = false
    @State private var secret = ""

    var body: some View {
        Section2(L("Where uploads go")) {
            Hint(L("Nothing is uploaded until you choose a place here. Captures started by other apps (grabwell-capture:// addresses) are never uploaded automatically."))
            destinationPicker(L("Pictures"), \.uploadImages, kind: .image)
            destinationPicker(L("Recordings and other files"), \.uploadFiles, kind: .file)
            destinationPicker(L("Text"), \.uploadText, kind: .text)
            destinationPicker(L("Link shortener"), \.shortener, kind: .link, s3: false)
        }
        Section2(L("After capturing")) {
            Toggle(L("Upload each screenshot"), isOn: $model.settings.uploadAfterScreenshot)
            Toggle(L("Upload each recording"), isOn: $model.settings.uploadAfterRecording)
            Toggle(L("Copy the link after an upload"), isOn: $model.settings.copyLinkAfterUpload)
            Hint(L("The link replaces the picture on the clipboard. Leave it off to keep the picture there; the notice has Copy Link."))
            Toggle(L("Shorten links"), isOn: $model.settings.shortenLinks).disabled(model.settings.shortener == .none)
            Picker(L("Ask before uploading files over"), selection: $model.settings.uploadWarnMB) {
                ForEach([25, 100, 500, 2000], id: \.self) { Text("\($0) MB").tag($0) }
                Text(L("Never ask")).tag(0)
            }.frame(maxWidth: 380)
        }
        Section2(L("Your uploaders")) {
            Hint(L("Any web service that takes a file and answers with a link: describe the request and where the link is in the answer. ShareX's .sxcu uploader files can be added as they are (double-click one, or Add)."))
            ForEach(uploaders) { u in
                HStack {
                    Image(systemName: "icloud.and.arrow.up").foregroundStyle(.secondary)
                    Text(u.name)
                    Text(u.destinationType).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button(L("Edit")) { editing = u }.controlSize(.small)
                    Button(L("Export…")) { export(u) }.controlSize(.small)
                    Button(L("Remove")) { controller.uploads.remove(u.name); refresh() }.controlSize(.small)
                }.frame(maxWidth: 560)
            }
            HStack {
                Button(L("New Uploader…")) {
                    var u = CustomUploader(name: L("My uploader"), requestURL: "https://")
                    u.url = "{json:url}"
                    editing = u
                }
                Button(L("Add an Uploader File…")) { addFile() }
            }
            if let e = editing {
                UploaderEditor(uploader: e, onSave: { u in
                    if u.name != e.name { controller.uploads.remove(e.name) }
                    _ = try? controller.uploads.add(u)
                    editing = nil
                    refresh()
                }, onCancel: { editing = nil }, onTest: { u in test(.custom(u.name), saving: u) })
            }
        }
        Section2(L("S3-compatible storage")) {
            Hint(L("Amazon S3, Cloudflare R2, Backblaze B2, MinIO and others. The secret key is kept in your keychain."))
            field(L("Address"), $model.settings.s3.endpoint, prompt: "https://s3.eu-west-1.amazonaws.com")
            field(L("Region"), $model.settings.s3.region, prompt: "us-east-1")
            field(L("Bucket"), $model.settings.s3.bucket, prompt: "my-screenshots")
            field(L("Access key"), $model.settings.s3.accessKeyID, prompt: "AKIA…")
            HStack {
                Text(L("Secret key")).frame(width: 110, alignment: .leading)
                SecureField(L("kept in the keychain"), text: $secret).frame(maxWidth: 330)
                Button(L("Save")) { Secrets.set(secret, for: "s3:" + model.settings.s3.accessKeyID); secret = "" }
                    .disabled(secret.isEmpty || model.settings.s3.accessKeyID.isEmpty)
            }
            field(L("Folder"), $model.settings.s3.folder, prompt: "{year}/{month}")
            field(L("Public address"), $model.settings.s3.publicURL, prompt: L("optional, e.g. https://img.example.com"))
            Toggle(L("Bucket name in the path (MinIO, R2, most services)"), isOn: $model.settings.s3.pathStyle)
            Picker(L("Links"), selection: $model.settings.s3.expiresHours) {
                Text(L("Plain links (the bucket must be public)")).tag(0)
                ForEach([1, 6, 24, 72, 168], id: \.self) { h in Text(String(format: L("Stop working after %@"), h < 24 ? "\(h) h" : "\(h / 24) d")).tag(h) }
            }.frame(maxWidth: 460)
            Button(L("Test")) { test(.s3) }.disabled(!model.settings.s3.isSet || testing)
        }
        if !testResult.isEmpty || testing {
            Section2(L("Test result")) {
                if testing { ProgressView().controlSize(.small) }
                Text(testResult).font(.system(.callout, design: .monospaced)).textSelection(.enabled).frame(maxWidth: 560, alignment: .leading)
            }
        }
        Section2(L("Watched folders")) {
            Hint(L("New files that appear in these folders are uploaded and their links copied (for example a folder another app saves into)."))
            ForEach(model.settings.watchedFolders, id: \.self) { w in
                HStack {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text((w.path as NSString).abbreviatingWithTildeInPath)
                    Spacer()
                    Button(L("Remove")) { model.settings.watchedFolders.removeAll { $0 == w } }.controlSize(.small)
                }.frame(maxWidth: 560)
            }
            Button(L("Add a Folder…")) {
                let p = NSOpenPanel()
                p.canChooseDirectories = true
                p.canChooseFiles = false
                p.prompt = L("Watch")
                if p.runModal() == .OK, let u = p.url, !model.settings.watchedFolders.contains(where: { $0.path == u.path }) {
                    model.settings.watchedFolders.append(WatchedFolder(path: u.path))
                }
            }
        }
        .onAppear { refresh() }
    }

    private func refresh() { controller.uploads.reload(); uploaders = controller.uploads.uploaders }

    private func field(_ title: String, _ value: Binding<String>, prompt: String) -> some View {
        HStack {
            Text(title).frame(width: 110, alignment: .leading)
            TextField(prompt, text: value).frame(maxWidth: 400)
        }
    }

    private func destinationPicker(_ title: String, _ key: WritableKeyPath<CaptureCore.Settings, UploadDestination>, kind: UploadKind, s3: Bool = true) -> some View {
        Picker(title, selection: Binding(get: { model.settings[keyPath: key] }, set: { model.settings[keyPath: key] = $0 })) {
            Text(kind == .link ? L("None") : L("Nowhere (uploads off)")).tag(UploadDestination.none)
            if s3 { Text(L("S3-compatible storage")).tag(UploadDestination.s3) }
            ForEach(uploaders.filter { $0.kinds.contains(kind) }) { Text($0.name).tag(UploadDestination.custom($0.name)) }
        }.frame(maxWidth: 460)
    }

    private func addFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "sxcu") ?? .json, .json]
        p.prompt = L("Add")
        guard p.runModal() == .OK, let u = p.url else { return }
        do { _ = try controller.uploads.addFile(u); refresh() } catch {
            testResult = L("That file isn't an uploader file: ") + error.localizedDescription
        }
    }

    private func export(_ u: CustomUploader) {
        let p = NSSavePanel()
        p.nameFieldStringValue = u.name + ".sxcu"
        guard p.runModal() == .OK, let url = p.url else { return }
        try? u.exported().write(to: url, options: .atomic)
    }

    /// Uploads a small test picture (or text, for a shortener: a link) and shows the link or the reason it failed.
    private func test(_ dest: UploadDestination, saving: CustomUploader? = nil) {
        if let saving { _ = try? controller.uploads.add(saving); refresh() }
        testing = true
        testResult = ""
        Task { @MainActor in
            defer { testing = false }
            do {
                if case .custom(let n) = dest, controller.uploads.uploader(n)?.kinds == [.link] {
                    let link = try await controller.uploads.shorten("https://grabwell.app", with: dest)
                    testResult = L("It works. Short link: ") + link
                    return
                }
                let img = SelfTest.testImage(width: 200, height: 80, text: "Grabwell test")
                let data = ImageFile.encode(img, format: .png, quality: 1, scale: 1) ?? Data()
                let r = try await controller.uploads.upload(data: data, fileName: "Grabwell test.png", kind: .image, to: dest)
                testResult = L("It works. Link: ") + (r.link ?? "") + (r.deletion.map { "\n" + L("Deletion link: ") + $0 } ?? "")
            } catch {
                testResult = UploadManager.explain(error) + "\n\n" + controller.uploads.lastResponse
            }
        }
    }
}

/// Fields of one uploader, in plain terms.
private struct UploaderEditor: View {
    @State var uploader: CustomUploader
    let onSave: (CustomUploader) -> Void
    let onCancel: () -> Void
    let onTest: (CustomUploader) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            row(L("Name"), $uploader.name, prompt: L("My uploader"))
            Picker(L("Used for"), selection: $uploader.destinationType) {
                Text(L("Pictures")).tag("ImageUploader")
                Text(L("Pictures and files")).tag("ImageUploader, FileUploader")
                Text(L("Files")).tag("FileUploader")
                Text(L("Text")).tag("TextUploader")
                Text(L("Shortening links")).tag("URLShortener")
                if !["ImageUploader", "ImageUploader, FileUploader", "FileUploader", "TextUploader", "URLShortener"].contains(uploader.destinationType) {
                    Text(uploader.destinationType).tag(uploader.destinationType)
                }
            }.frame(maxWidth: 420)
            HStack {
                Picker(L("Method"), selection: $uploader.requestMethod) {
                    ForEach(["POST", "PUT", "PATCH", "GET"], id: \.self) { Text($0).tag($0) }
                }.frame(width: 160)
                TextField("https://", text: $uploader.requestURL)
            }.frame(maxWidth: 560)
            Picker(L("Sends"), selection: $uploader.body) {
                Text(L("A form with the file (multipart)")).tag(CustomUploader.Body.multipart)
                Text(L("The file alone (binary)")).tag(CustomUploader.Body.binary)
                Text(L("Form fields")).tag(CustomUploader.Body.form)
                Text("JSON").tag(CustomUploader.Body.json)
                Text("XML").tag(CustomUploader.Body.xml)
                Text(L("Nothing")).tag(CustomUploader.Body.none)
            }.frame(maxWidth: 420)
            if uploader.body == .multipart { row(L("File field name"), Binding(get: { uploader.fileFormName ?? "" }, set: { uploader.fileFormName = $0 }), prompt: "file") }
            if uploader.body == .json || uploader.body == .xml {
                row(L("Body"), Binding(get: { uploader.data ?? "" }, set: { uploader.data = $0 }), prompt: #"{"url": "{input}"}"#)
            }
            pairs(L("Headers"), Binding(get: { uploader.headers ?? [:] }, set: { uploader.headers = $0.isEmpty ? nil : $0 }), prompt: "Authorization: Bearer …")
            if uploader.body == .multipart || uploader.body == .form {
                pairs(L("Form fields"), Binding(get: { uploader.arguments ?? [:] }, set: { uploader.arguments = $0.isEmpty ? nil : $0 }), prompt: "title: {filename}")
            }
            pairs(L("Query"), Binding(get: { uploader.parameters ?? [:] }, set: { uploader.parameters = $0.isEmpty ? nil : $0 }), prompt: "key: value")
            row(L("Link"), Binding(get: { uploader.url ?? "" }, set: { uploader.url = $0 }), prompt: "{json:data.link}")
            row(L("Deletion link"), Binding(get: { uploader.deletionURL ?? "" }, set: { uploader.deletionURL = $0 }), prompt: L("optional"))
            row(L("Error text"), Binding(get: { uploader.errorMessage ?? "" }, set: { uploader.errorMessage = $0 }), prompt: "{json:error.message}")
            Hint(L("In the link fields: {json:path.to.value}, {regex:pattern|1}, {header:Location}, {response}. In the request: {filename}, {input} (the text or link). Empty Link = the whole answer."))
            HStack {
                Button(L("Save")) { onSave(uploader) }.keyboardShortcut(.defaultAction)
                Button(L("Test")) { onTest(uploader) }
                Button(L("Cancel")) { onCancel() }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        .frame(maxWidth: 600)
    }

    private func row(_ title: String, _ value: Binding<String>, prompt: String) -> some View {
        HStack {
            Text(title).frame(width: 110, alignment: .leading)
            TextField(prompt, text: value)
        }.frame(maxWidth: 560)
    }

    /// "Key: value" lines.
    private func pairs(_ title: String, _ value: Binding<[String: String]>, prompt: String) -> some View {
        HStack(alignment: .top) {
            Text(title).frame(width: 110, alignment: .leading)
            TextField(prompt, text: Binding(
                get: { value.wrappedValue.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n") },
                set: { text in
                    var d: [String: String] = [:]
                    for line in text.split(separator: "\n") {
                        guard let c = line.firstIndex(of: ":") else { continue }
                        let k = line[..<c].trimmingCharacters(in: .whitespaces)
                        if !k.isEmpty { d[k] = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces) }
                    }
                    value.wrappedValue = d
                }), axis: .vertical).lineLimit(1...4)
        }.frame(maxWidth: 560)
    }
}
