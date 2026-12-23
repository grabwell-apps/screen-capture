import CryptoKit
import Foundation

// MARK: - Custom uploaders (compatible with ShareX's published .sxcu file format)

/// A web service described by the user: where to send the file, how, and where the link is in the answer.
/// Stored with the same field names as ShareX's .sxcu files, so shared uploader files can be added and exported.
public struct CustomUploader: Codable, Equatable, Identifiable, Sendable {
    public enum Body: String, Codable, Sendable { case none = "None", multipart = "MultipartFormData", form = "FormURLEncoded", json = "JSON", xml = "XML", binary = "Binary" }

    public var id: String { name }
    public var version: String? = "15.0.0"
    public var name: String
    /// ImageUploader, TextUploader, FileUploader, URLShortener, URLSharingService.
    public var destinationType: String = "ImageUploader, FileUploader"
    public var requestMethod: String = "POST"
    public var requestURL: String
    public var parameters: [String: String]? = nil
    public var headers: [String: String]? = nil
    public var body: Body = .multipart
    public var arguments: [String: String]? = nil
    public var fileFormName: String? = "file"
    public var data: String? = nil
    public var url: String? = nil
    public var thumbnailURL: String? = nil
    public var deletionURL: String? = nil
    public var errorMessage: String? = nil

    enum CodingKeys: String, CodingKey {
        case version = "Version", name = "Name", destinationType = "DestinationType", requestMethod = "RequestMethod"
        case requestURL = "RequestURL", parameters = "Parameters", headers = "Headers", body = "Body", arguments = "Arguments"
        case fileFormName = "FileFormName", data = "Data", url = "URL", thumbnailURL = "ThumbnailURL", deletionURL = "DeletionURL"
        case errorMessage = "ErrorMessage"
    }

    public init(name: String, requestURL: String) { self.name = name; self.requestURL = requestURL }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Custom uploader"
        destinationType = try c.decodeIfPresent(String.self, forKey: .destinationType) ?? "ImageUploader, FileUploader"
        requestMethod = (try c.decodeIfPresent(String.self, forKey: .requestMethod) ?? "POST").uppercased()
        requestURL = try c.decode(String.self, forKey: .requestURL)
        parameters = try c.decodeIfPresent([String: String].self, forKey: .parameters)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers)
        body = (try? c.decodeIfPresent(Body.self, forKey: .body)) ?? nil ?? .multipart
        arguments = try c.decodeIfPresent([String: String].self, forKey: .arguments)
        fileFormName = try c.decodeIfPresent(String.self, forKey: .fileFormName)
        data = try c.decodeIfPresent(String.self, forKey: .data)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        thumbnailURL = try c.decodeIfPresent(String.self, forKey: .thumbnailURL)
        deletionURL = try c.decodeIfPresent(String.self, forKey: .deletionURL)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
    }

    public static func load(_ data: Data) throws -> CustomUploader { try JSONDecoder().decode(CustomUploader.self, from: data) }

    public func exported() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data()
    }

    public var kinds: Set<UploadKind> {
        var out: Set<UploadKind> = []
        let t = destinationType.lowercased()
        if t.contains("image") { out.insert(.image) }
        if t.contains("text") { out.insert(.text) }
        if t.contains("file") { out.formUnion([.file, .image, .text]) }
        if t.contains("shortener") { out.insert(.link) }
        return out
    }

    /// Where the file goes: the request, ready to send. `input` is the text or link for text hosts and shorteners.
    public func request(file: Data?, fileName: String, mimeType: String, input: String? = nil, boundary: String = "GrabwellBoundary\(UUID().uuidString.prefix(8))") throws -> (url: URL, method: String, headers: [String: String], body: Data) {
        func fill(_ s: String) -> String {
            s.replacingOccurrences(of: "{filename}", with: fileName)
                .replacingOccurrences(of: "$filename$", with: fileName)
                .replacingOccurrences(of: "{input}", with: input ?? "")
                .replacingOccurrences(of: "$input$", with: input ?? "")
        }
        guard var comps = URLComponents(string: fill(requestURL)), let scheme = comps.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw UploadError.badSetup("The request address must start with https://")
        }
        if let p = parameters, !p.isEmpty {
            comps.queryItems = (comps.queryItems ?? []) + p.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: fill($0.value)) }
        }
        guard let url = comps.url else { throw UploadError.badSetup("The request address isn't valid.") }
        var h = (headers ?? [:]).mapValues(fill)
        var bodyData = Data()
        switch body {
        case .none: break
        case .multipart:
            h["Content-Type"] = "multipart/form-data; boundary=\(boundary)"
            func line(_ s: String) { bodyData.append(Data((s + "\r\n").utf8)) }
            for (k, v) in (arguments ?? [:]).sorted(by: { $0.key < $1.key }) {
                line("--\(boundary)")
                line("Content-Disposition: form-data; name=\"\(k)\"")
                line("")
                line(fill(v))
            }
            if let file, let field = fileFormName, !field.isEmpty {
                line("--\(boundary)")
                line("Content-Disposition: form-data; name=\"\(field)\"; filename=\"\(fileName.replacingOccurrences(of: "\"", with: "'"))\"")
                line("Content-Type: \(mimeType)")
                line("")
                bodyData.append(file)
                line("")
            }
            line("--\(boundary)--")
        case .form:
            h["Content-Type"] = "application/x-www-form-urlencoded"
            var c = URLComponents()
            c.queryItems = (arguments ?? [:]).sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: fill($0.value)) }
            bodyData = Data((c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        case .json, .xml:
            h["Content-Type"] = body == .json ? "application/json" : "application/xml"
            bodyData = Data(fill(data ?? "").utf8)
        case .binary:
            h["Content-Type"] = mimeType
            bodyData = file ?? Data()
        }
        return (url, requestMethod, h, bodyData)
    }

    /// The link (and thumbnail, deletion link) read from the service's answer.
    public func result(response: String, headers: [String: String]) -> UploadResult {
        func eval(_ t: String?) -> String? {
            guard let t, !t.isEmpty else { return nil }
            let v = ResponseTemplate.evaluate(t, response: response, headers: headers).trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? nil : v
        }
        let link = url.flatMap { $0.isEmpty ? nil : $0 } == nil ? response.trimmingCharacters(in: .whitespacesAndNewlines) : eval(url)
        return UploadResult(link: link, thumbnail: eval(thumbnailURL), deletion: eval(deletionURL), error: eval(errorMessage))
    }
}

public enum UploadKind: String, Codable, CaseIterable, Sendable { case image, file, text, link }

public struct UploadResult: Equatable, Sendable {
    public var link: String?
    public var thumbnail: String?
    public var deletion: String?
    public var error: String?
    public init(link: String?, thumbnail: String? = nil, deletion: String? = nil, error: String? = nil) {
        self.link = link; self.thumbnail = thumbnail; self.deletion = deletion; self.error = error
    }
}

public enum UploadError: LocalizedError, Equatable {
    case badSetup(String)
    case http(Int, String)
    case noLink(String)

    public var errorDescription: String? {
        switch self {
        case .badSetup(let s): return s
        case .http(let code, let body): return UploadError.explain(code) + (body.isEmpty ? "" : "\n" + String(body.prefix(300)))
        case .noLink(let body): return "The upload worked but no link was found in the answer." + (body.isEmpty ? "" : "\n" + String(body.prefix(300)))
        }
    }

    /// What an HTTP status means for the user.
    public static func explain(_ code: Int) -> String {
        switch code {
        case 400: return "The service didn't accept the request (400). Check the uploader's settings."
        case 401: return "The service needs a sign-in or a valid key (401). Check the key or token."
        case 403: return "The service refused the upload (403): the key may be wrong, lack permission, or the Mac's clock may be off."
        case 404: return "Nothing was found at that address (404). Check the address, bucket or region."
        case 301, 307, 308: return "The service points somewhere else (\(code)): the region or address is probably wrong."
        case 413: return "The file is too big for the service (413)."
        case 429: return "Too many uploads for now (429). Wait a little and try again."
        case 500...599: return "The service had a problem (\(code)). Try again later."
        default: return "The service answered with an error (\(code))."
        }
    }
}

/// Reads values out of a service's answer: {json:data.link}, {regex:pattern|1}, {header:Location}, {response}; the
/// older $json:data.link$ form is understood too.
public enum ResponseTemplate {
    public static func evaluate(_ template: String, response: String, headers: [String: String]) -> String {
        var t = template
        // Older form: $json:path$ → {json:path}
        if let re = try? NSRegularExpression(pattern: #"\$(json|regex|xml|header|response)(:[^$]*)?\$"#) {
            let ns = t as NSString
            var out = ""
            var last = 0
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                out += "{" + ns.substring(with: NSRange(location: m.range.location + 1, length: m.range.length - 2)) + "}"
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            t = out
        }
        var result = ""
        var i = t.startIndex
        while i < t.endIndex {
            if t[i] == "{", let close = matchingBrace(t, from: i) {
                let inner = String(t[t.index(after: i)..<close])
                result += value(inner, response: response, headers: headers)
                i = t.index(after: close)
            } else {
                result.append(t[i])
                i = t.index(after: i)
            }
        }
        return result
    }

    private static func matchingBrace(_ s: String, from: String.Index) -> String.Index? {
        var depth = 0
        var i = from
        while i < s.endIndex {
            if s[i] == "{" { depth += 1 }
            if s[i] == "}" { depth -= 1; if depth == 0 { return i } }
            i = s.index(after: i)
        }
        return nil
    }

    private static func value(_ inner: String, response: String, headers: [String: String]) -> String {
        let (name, arg): (String, String) = {
            guard let c = inner.firstIndex(of: ":") else { return (inner, "") }
            return (String(inner[..<c]), String(inner[inner.index(after: c)...]))
        }()
        switch name.lowercased() {
        case "response": return response
        case "json": return json(path: arg, in: response) ?? ""
        case "header": return headers.first { $0.key.lowercased() == arg.lowercased() }?.value ?? ""
        case "regex":
            let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
            guard let pattern = parts.first, let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: response, range: NSRange(response.startIndex..., in: response)) else { return "" }
            let group = parts.count > 1 ? Int(parts[1]) ?? 0 : (m.numberOfRanges > 1 ? 1 : 0)
            guard group < m.numberOfRanges, let r = Range(m.range(at: group), in: response) else { return "" }
            return String(response[r])
        default: return "{" + inner + "}"
        }
    }

    /// A value at a dot path such as `data.link`, `files[0].url` or `[0].src`.
    public static func json(path: String, in response: String) -> String? {
        guard var node = try? JSONSerialization.jsonObject(with: Data(response.utf8), options: [.fragmentsAllowed]) else { return nil }
        let p = path.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$.", with: "")
        var tokens: [String] = []
        var cur = ""
        for ch in p {
            if ch == "." { if !cur.isEmpty { tokens.append(cur) }; cur = "" }
            else if ch == "[" { if !cur.isEmpty { tokens.append(cur) }; cur = "[" }
            else if ch == "]" { cur += "]"; tokens.append(cur); cur = "" }
            else { cur.append(ch) }
        }
        if !cur.isEmpty { tokens.append(cur) }
        for tok in tokens {
            if tok.hasPrefix("["), let n = Int(tok.dropFirst().dropLast()), let a = node as? [Any], n >= 0, n < a.count { node = a[n] }
            else if let d = node as? [String: Any], let v = d[tok] { node = v }
            else { return nil }
        }
        switch node {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        case is NSNull: return nil
        default:
            return (try? JSONSerialization.data(withJSONObject: node, options: [.withoutEscapingSlashes])).flatMap { String(data: $0, encoding: .utf8) }
        }
    }
}

// MARK: - S3-compatible storage (Amazon S3, Cloudflare R2, Backblaze B2, MinIO…)

public struct S3Destination: Codable, Equatable, Sendable {
    /// e.g. https://s3.eu-west-1.amazonaws.com, https://<account>.r2.cloudflarestorage.com
    public var endpoint = ""
    public var region = "us-east-1"
    public var bucket = ""
    public var accessKeyID = ""
    /// Folder inside the bucket; may use the file-name placeholders ({year}, {month}…).
    public var folder = "{year}/{month}"
    /// Address the files are reached at (a custom domain or the bucket's public address); empty = the endpoint.
    public var publicURL = ""
    /// Bucket in the path (MinIO, most others) or in the host name (Amazon's usual form).
    public var pathStyle = true
    /// 0 = a plain link (the bucket must be public); otherwise a link that stops working after this many hours.
    public var expiresHours = 0
    public init() {}

    public var isSet: Bool { !endpoint.isEmpty && !bucket.isEmpty && !accessKeyID.isEmpty }

    /// Where the object goes, and the plain link to it.
    public func objectURL(key: String) -> URL? {
        guard let base = URL(string: endpoint), let host = base.host else { return nil }
        let k = S3Signer.encodePath(key)
        var c = URLComponents()
        c.scheme = base.scheme ?? "https"
        c.port = base.port
        if pathStyle { c.host = host; c.percentEncodedPath = "/" + bucket + "/" + k }
        else { c.host = bucket + "." + host; c.percentEncodedPath = "/" + k }
        return c.url
    }

    public func publicLink(key: String) -> String? {
        let p = publicURL.trimmingCharacters(in: .whitespaces)
        if p.isEmpty { return objectURL(key: key)?.absoluteString }
        return (p.hasSuffix("/") ? String(p.dropLast()) : p) + "/" + S3Signer.encodePath(key)
    }
}

/// AWS Signature Version 4 (the signing S3-compatible services use), from the published specification.
public enum S3Signer {
    public static func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }
    public static func sha256(_ d: Data) -> String { hex(SHA256.hash(data: d)) }

    static func hmac(_ key: Data, _ s: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(s.utf8), using: SymmetricKey(data: key))) }

    /// Encodes each part of a key the way S3 expects (slashes kept).
    public static func encodePath(_ key: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return key.split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }.joined(separator: "/")
    }

    static func encodeQuery(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func stamp(_ date: Date) -> (String, String) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let full = f.string(from: date)
        return (full, String(full.prefix(8)))
    }

    static func signingKey(secret: String, day: String, region: String) -> Data {
        let k1 = hmac(Data(("AWS4" + secret).utf8), day)
        return hmac(hmac(hmac(k1, region), "s3"), "aws4_request")
    }

    /// Headers to add to a request (including Authorization). `headers` must include any other headers to be signed.
    public static func sign(method: String, url: URL, headers: [String: String], payloadHash: String,
                            accessKey: String, secret: String, region: String, date: Date) -> [String: String] {
        let (amzDate, day) = stamp(date)
        var h = headers
        h["host"] = url.host.map { h in url.port.map { "\(h):\($0)" } ?? h }
        h["x-amz-date"] = amzDate
        h["x-amz-content-sha256"] = payloadHash
        let lower = Dictionary(h.map { ($0.key.lowercased(), $0.value.trimmingCharacters(in: .whitespaces)) }, uniquingKeysWith: { a, _ in a })
        let names = lower.keys.sorted()
        let canonicalHeaders = names.map { "\($0):\(lower[$0]!)\n" }.joined()
        let signedHeaders = names.joined(separator: ";")
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "/"
        let query = canonicalQuery(url)
        let canonical = [method, path.isEmpty ? "/" : path, query, canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        let scope = "\(day)/\(region)/s3/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", amzDate, scope, sha256(Data(canonical.utf8))].joined(separator: "\n")
        let sig = hex(hmac(signingKey(secret: secret, day: day, region: region), toSign))
        var out = h
        out["Authorization"] = "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope),SignedHeaders=\(signedHeaders),Signature=\(sig)"
        out.removeValue(forKey: "host")
        return out
    }

    static func canonicalQuery(_ url: URL) -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.map { (encodeQuery($0.name), encodeQuery($0.value ?? "")) }.sorted { $0 < $1 }.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    /// A link that works without signing in, until it expires.
    public static func presign(url: URL, accessKey: String, secret: String, region: String, date: Date, expires: Int) -> URL? {
        let (amzDate, day) = stamp(date)
        let scope = "\(day)/\(region)/s3/aws4_request"
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = url.host else { return nil }
        let hostValue = url.port.map { "\(host):\($0)" } ?? host
        let params: [(String, String)] = [("X-Amz-Algorithm", "AWS4-HMAC-SHA256"), ("X-Amz-Credential", "\(accessKey)/\(scope)"),
                                          ("X-Amz-Date", amzDate), ("X-Amz-Expires", String(expires)), ("X-Amz-SignedHeaders", "host")]
        let query = params.map { (encodeQuery($0.0), encodeQuery($0.1)) }.sorted { $0 < $1 }.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        let canonical = ["GET", c.percentEncodedPath, query, "host:\(hostValue)\n", "host", "UNSIGNED-PAYLOAD"].joined(separator: "\n")
        let toSign = ["AWS4-HMAC-SHA256", amzDate, scope, sha256(Data(canonical.utf8))].joined(separator: "\n")
        let sig = hex(hmac(signingKey(secret: secret, day: day, region: region), toSign))
        c.percentEncodedQuery = query + "&X-Amz-Signature=" + sig
        return c.url
    }
}

/// Where each kind of upload goes.
public enum UploadDestination: Codable, Equatable, Hashable, Sendable {
    case none
    case s3
    case custom(String)

    public var label: String {
        switch self {
        case .none: return "Nowhere (uploads off)"
        case .s3: return "S3-compatible storage"
        case .custom(let n): return n
        }
    }
}

/// A folder watched for new files, which are uploaded (with the link copied) as they appear.
public struct WatchedFolder: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var includeSubfolders = false
    public init(path: String) { self.path = path }
}

/// Reverse image search of an uploaded picture's link.
public enum ImageSearch {
    public static func lens(_ link: String) -> URL? {
        var c = URLComponents(string: "https://lens.google.com/uploadbyurl")
        c?.queryItems = [URLQueryItem(name: "url", value: link)]
        return c?.url
    }
}
