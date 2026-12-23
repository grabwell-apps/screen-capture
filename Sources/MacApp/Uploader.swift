import AppKit
import CaptureCore
import Security
import UniformTypeIdentifiers

/// Secrets (the S3 secret key) in the login keychain. The self-test keeps them in memory instead.
enum Secrets {
    private static let service = "app.grabwell.capture.uploads"
    private static var memory: [String: String] = [:]

    static func get(_ account: String) -> String? {
        if System.selfTest { return memory[account] }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func set(_ value: String, for account: String) {
        if System.selfTest { memory[account] = value; return }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Sends captures to the chosen service and hands back the link. Uploads only happen once the user has chosen a
/// destination; nothing is ever sent anywhere by default.
final class UploadManager {
    let model: AppModel
    let folder: URL
    private(set) var uploaders: [CustomUploader] = []
    /// The last answer from a service, for Settings' Test (status, headers, text).
    private(set) var lastResponse = ""
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 30 * 60
        c.httpAdditionalHeaders = ["User-Agent": "GrabwellCapture"]
        return URLSession(configuration: c)
    }()

    init(model: AppModel, folder: URL) {
        self.model = model
        self.folder = folder
        reload()
    }

    // MARK: Custom uploaders (files in the app's data folder, one .sxcu each)

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        uploaders = files.filter { $0.pathExtension.lowercased() == "sxcu" }
            .compactMap { try? CustomUploader.load(Data(contentsOf: $0)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func file(for name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return folder.appendingPathComponent(safe + ".sxcu")
    }

    /// Adds (or replaces) an uploader; returns its name.
    @discardableResult
    func add(_ u: CustomUploader) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = file(for: u.name)
        try u.exported().write(to: f, options: .atomic)
        // It may hold a key or token: readable by this user only.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
        reload()
        return u.name
    }

    func addFile(_ url: URL) throws -> String { try add(CustomUploader.load(Data(contentsOf: url))) }

    func remove(_ name: String) {
        try? FileManager.default.removeItem(at: file(for: name))
        let s = model.settings
        for kp in [\Settings.uploadImages, \Settings.uploadFiles, \Settings.uploadText, \Settings.shortener] where s[keyPath: kp] == .custom(name) {
            model.settings[keyPath: kp] = .none
        }
        reload()
    }

    func uploader(_ name: String) -> CustomUploader? { uploaders.first { $0.name == name } }

    // MARK: Uploading

    static func kind(of url: URL) -> UploadKind {
        guard let t = UTType(filenameExtension: url.pathExtension) else { return .file }
        if t.conforms(to: .image) { return .image }
        if t.conforms(to: .plainText) { return .text }
        return .file
    }

    func destination(for kind: UploadKind) -> UploadDestination {
        let s = model.settings
        switch kind {
        case .image: return s.uploadImages != .none ? s.uploadImages : s.uploadFiles
        case .file: return s.uploadFiles
        case .text: return s.uploadText != .none ? s.uploadText : s.uploadFiles
        case .link: return s.shortener
        }
    }

    var canUpload: Bool { destination(for: .image) != .none || destination(for: .file) != .none }

    /// Sends one file and returns the link (shortened when chosen).
    func upload(data: Data, fileName: String, kind: UploadKind, to dest: UploadDestination? = nil) async throws -> UploadResult {
        let target = dest ?? destination(for: kind)
        let mime = UTType(filenameExtension: (fileName as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        var result: UploadResult
        switch target {
        case .none:
            throw UploadError.badSetup(L("No upload destination is chosen. Choose one in Settings › Uploads."))
        case .custom(let name):
            guard let u = uploader(name) else { throw UploadError.badSetup(String(format: L("The uploader “%@” is missing."), name)) }
            let input = kind == .text ? String(data: data, encoding: .utf8) : nil
            let r = try u.request(file: kind == .text && u.body != .multipart ? nil : data, fileName: fileName, mimeType: mime, input: input)
            let (body, headers, status) = try await send(r.url, method: r.method, headers: r.headers, body: r.body)
            guard (200..<300).contains(status) else { throw UploadError.http(status, body) }
            result = u.result(response: body, headers: headers)
            if let e = result.error, result.link == nil { throw UploadError.badSetup(e) }
            guard result.link != nil else { throw UploadError.noLink(body) }
        case .s3:
            result = try await uploadS3(data: data, fileName: fileName, mime: mime)
        }
        if model.settings.shortenLinks, kind != .link, model.settings.shortener != .none, let link = result.link {
            result.link = (try? await shorten(link)) ?? link
        }
        return result
    }

    func shorten(_ link: String, with dest: UploadDestination? = nil) async throws -> String {
        guard case .custom(let name) = dest ?? model.settings.shortener, let u = uploader(name) else {
            throw UploadError.badSetup(L("No link shortener is chosen."))
        }
        let r = try u.request(file: nil, fileName: "", mimeType: "text/plain", input: link)
        let (body, headers, status) = try await send(r.url, method: r.method, headers: r.headers, body: r.body)
        guard (200..<300).contains(status) else { throw UploadError.http(status, body) }
        guard let short = u.result(response: body, headers: headers).link else { throw UploadError.noLink(body) }
        return short
    }

    private func uploadS3(data: Data, fileName: String, mime: String) async throws -> UploadResult {
        let d = model.settings.s3
        guard d.isSet, let secret = Secrets.get("s3:" + d.accessKeyID), !secret.isEmpty else {
            throw UploadError.badSetup(L("S3 storage isn't set up: the address, bucket, access key and secret key are needed."))
        }
        let folderName = FileNaming.name(pattern: d.folder).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let key = (folderName.isEmpty ? "" : folderName + "/") + fileName
        guard let url = d.objectURL(key: key) else { throw UploadError.badSetup(L("The S3 address isn't valid.")) }
        let headers = S3Signer.sign(method: "PUT", url: url, headers: ["Content-Type": mime], payloadHash: S3Signer.sha256(data),
                                    accessKey: d.accessKeyID, secret: secret, region: d.region, date: Date())
        let (body, _, status) = try await send(url, method: "PUT", headers: headers, body: data)
        guard (200..<300).contains(status) else { throw UploadError.http(status, body) }
        if d.expiresHours > 0 {
            let link = S3Signer.presign(url: url, accessKey: d.accessKeyID, secret: secret, region: d.region, date: Date(),
                                        expires: min(7 * 24, d.expiresHours) * 3600)
            return UploadResult(link: link?.absoluteString)
        }
        return UploadResult(link: d.publicLink(key: key))
    }

    private func send(_ url: URL, method: String, headers: [String: String], body: Data) async throws -> (String, [String: String], Int) {
        var req = URLRequest(url: url)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response): (Data, URLResponse)
        if method == "GET" || body.isEmpty {
            (data, response) = try await session.data(for: req)
        } else {
            (data, response) = try await session.upload(for: req, from: body)
        }
        let http = response as? HTTPURLResponse
        let text = String(decoding: data, as: UTF8.self)
        var h: [String: String] = [:]
        for (k, v) in http?.allHeaderFields ?? [:] { h["\(k)"] = "\(v)" }
        let status = http?.statusCode ?? 0
        lastResponse = "HTTP \(status)\n" + h.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n") + "\n\n" + String(text.prefix(4000))
        return (text, h, status)
    }

    /// What went wrong, in plain words (no internet, host not found, a refused key…).
    static func explain(_ error: Error) -> String {
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet: return L("The Mac isn't connected to the internet.")
            case .cannotFindHost, .dnsLookupFailed: return L("That address couldn't be found. Check it for typing mistakes.")
            case .timedOut: return L("The service didn't answer in time. Try again.")
            case .serverCertificateUntrusted, .secureConnectionFailed, .serverCertificateHasBadDate:
                return L("A secure connection couldn't be made. Check the address, and that the Mac's date and time are right.")
            case .cancelled: return L("The upload was stopped.")
            case .appTransportSecurityRequiresSecureConnection: return L("Only https:// addresses can be used (or a server on this Mac or its local network).")
            default: return u.localizedDescription
            }
        }
        return error.localizedDescription
    }
}
