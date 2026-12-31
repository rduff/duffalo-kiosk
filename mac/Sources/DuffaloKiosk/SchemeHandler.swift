import Foundation
import WebKit
import UniformTypeIdentifiers

/// Serves the page to the web view at duffalo-kiosk://app/kiosk/, with the same routes as the
/// Node server: the page's files, /settings, /list/backgrounds, /log, /health and each feed.
/// No network port is opened.
@MainActor
final class SchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "duffalo-kiosk"
    static let origin = "\(scheme)://app"
    static let pageURL = URL(string: "\(origin)/kiosk/")!

    private let cache: FeedCache
    private let settings: () -> KioskSettings
    /// The long side, in pixels, of the screen the page is on; photos are scaled to it.
    var maxPixel: () -> Int = { 2560 }
    private var active = Set<ObjectIdentifier>()

    init(cache: FeedCache, settings: @escaping () -> KioskSettings) {
        self.cache = cache
        self.settings = settings
    }

    struct Response: Sendable {
        var status = 200
        var type = "application/json"
        var body = Data()
        var cacheable = false

        static func json(_ data: Data) -> Response { Response(body: data) }
        static func error(_ status: Int, _ message: String) -> Response {
            Response(status: status, body: (try? JSONSerialization.data(withJSONObject: ["error": message])) ?? Data())
        }
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        active.insert(id)
        let request = task.request
        let snapshot = settings()
        Task {
            let response = await route(request, settings: snapshot)
            // A task the web view has already stopped must not be answered.
            guard active.remove(id) != nil, let url = request.url else { return }
            var headers = ["Content-Type": response.type, "Content-Length": "\(response.body.count)"]
            headers["Cache-Control"] = response.cacheable ? "max-age=86400" : "no-store"
            let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: headers)!
            task.didReceive(http)
            task.didReceive(response.body)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        active.remove(ObjectIdentifier(task))
    }

    private func route(_ request: URLRequest, settings: KioskSettings) async -> Response {
        guard let url = request.url else { return .error(400, "no URL") }
        var path = url.path(percentEncoded: false)
        guard path == "/kiosk" || path.hasPrefix("/kiosk/") else { return .error(404, "not found") }
        path = String(path.dropFirst("/kiosk".count))
        if path.hasSuffix("/") { path.removeLast() }

        switch path {
        case "", "/index.html":
            return file(Paths.web.appendingPathComponent("index.html"))
        case "/styles.css", "/favicon.ico":
            return file(Paths.web.appendingPathComponent(String(path.dropFirst())))
        case "/settings":
            return .json(settings.forPage())
        case "/health":
            return .json(await cache.health())
        case "/log":
            if let body = Self.body(of: request),
               let message = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["message"] as? String {
                log("page: \(message)")
            }
            return .json(Data(#"{"status":"ok"}"#.utf8))
        case "/list/backgrounds":
            return .json(await backgrounds(settings.panels.background))
        case "/list/beautiful":
            return .json(list(Paths.beautiful, as: "beautiful"))
        default:
            break
        }
        if path.hasPrefix("/images/icons/") {
            return file(Paths.web.appendingPathComponent("images/icons"), named: String(path.dropFirst("/images/icons/".count)), cacheable: true)
        }
        // Photos identifiers and folder paths contain slashes, so they arrive percent-encoded
        // as one path segment.
        let encoded = url.path(percentEncoded: true)
        if encoded.hasPrefix("/kiosk/images/photos/"),
           let id = String(encoded.dropFirst("/kiosk/images/photos/".count)).removingPercentEncoding {
            let maxPixel = maxPixel()
            guard let data = await PhotoLibrary.jpeg(id: id, maxPixel: maxPixel) else { return .error(404, "photo not available") }
            return Response(type: "image/jpeg", body: data, cacheable: true)
        }
        if encoded.hasPrefix("/kiosk/images/folder/"),
           let relative = String(encoded.dropFirst("/kiosk/images/folder/".count)).removingPercentEncoding,
           let folder = settings.panels.background.folder {
            let maxPixel = maxPixel()
            guard let data = await FolderSource.jpeg(folder: folder, relative: relative, maxPixel: maxPixel) else { return .error(404, "not found") }
            return Response(type: "image/jpeg", body: data, cacheable: true)
        }
        if path.hasPrefix("/images/backgrounds/") {
            return file(Paths.backgrounds, named: String(path.dropFirst("/images/backgrounds/".count)), cacheable: true)
        }
        if path.hasPrefix("/images/beautiful/") {
            return file(Paths.beautiful, named: String(path.dropFirst("/images/beautiful/".count)), cacheable: true)
        }
        let name = String(path.dropFirst())
        guard !name.contains("/"), await cache.isServed(name) else { return .error(404, "invalid cache key \"\(name)\"") }
        // A known feed with nothing cached means the upstream fetch failed.
        guard let data = await cache.get(name) else { return .error(503, "\(name) data unavailable") }
        return .json(data)
    }

    /// A file directly inside `dir`, by name only, so a request can't climb out of it.
    private func file(_ dir: URL, named name: String, cacheable: Bool = false) -> Response {
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { return .error(404, "not found") }
        return file(dir.appendingPathComponent(name), cacheable: cacheable)
    }

    private func file(_ url: URL, cacheable: Bool = false) -> Response {
        guard let data = try? Data(contentsOf: url) else { return .error(404, "not found") }
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return Response(type: type == "text/html" ? "text/html; charset=utf-8" : type, body: data, cacheable: cacheable)
    }

    /// The backdrop's photos from the chosen source. If that source has nothing to show
    /// (no access to Photos, a missing album or folder), the saved Unsplash photos stand in
    /// rather than leaving the screen grey.
    private func backgrounds(_ panel: KioskSettings.Background) async -> Data {
        let encode = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
        var urls: [String] = []
        switch panel.source {
        case "photos":
            if let album = panel.album {
                urls = await Task.detached { PhotoLibrary.assetIDs(album: album) }.value
                    .map { "\(Self.origin)/kiosk/images/photos/\(encode($0))" }
            }
            if urls.isEmpty { log("no photos to show from Photos (access: \(PhotoLibrary.status.rawValue), album: \(panel.albumTitle ?? "none")); using saved backdrops") }
        case "folder":
            if let folder = panel.folder {
                let subfolders = panel.subfolders
                urls = await Task.detached { FolderSource.list(folder: folder, subfolders: subfolders) }.value
                    .map { "\(Self.origin)/kiosk/images/folder/\(encode($0))" }
            }
            if urls.isEmpty { log("no photos found in \(panel.folder ?? "(no folder chosen)"); using saved backdrops") }
        default:
            break
        }
        if urls.isEmpty { return savedBackdrops() }
        return (try? JSONSerialization.data(withJSONObject: urls)) ?? Data("[]".utf8)
    }

    /// Unsplash photos, each with its credit, then any image files in the backgrounds folder
    /// (which you can add yourself).
    private func savedBackdrops() -> Data {
        let size = maxPixel()
        let unsplash: [Any] = UnsplashPhoto.all().map { $0.entry(maxPixel: size) }
        let files = (try? JSONSerialization.jsonObject(with: list(Paths.backgrounds, as: "backgrounds")) as? [Any]) ?? []
        return (try? JSONSerialization.data(withJSONObject: unsplash + files)) ?? Data("[]".utf8)
    }

    private func list(_ dir: URL, as route: String) -> Data {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let images = names
            .filter { ["jpg", "jpeg", "png", "webp", "gif", "avif", "svg", "heic"].contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted()
            .map { "\(Self.origin)/kiosk/images/\(route)/\($0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0)" }
        return (try? JSONSerialization.data(withJSONObject: images)) ?? Data("[]".utf8)
    }

    private static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
