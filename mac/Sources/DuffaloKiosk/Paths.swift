import Foundation

/// Where the app keeps things. DUFFALO_KIOSK_HOME moves all of it, so a test run never
/// touches the real settings, cache or photos.
enum Paths {
    static let appName = "Duffalo Kiosk"

    static let home: URL = {
        if let override = ProcessInfo.processInfo.environment["DUFFALO_KIOSK_HOME"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName, isDirectory: true)
    }()

    static let settingsFile = home.appendingPathComponent("settings.json")
    static let cache = home.appendingPathComponent("cache", isDirectory: true)
    static let backgrounds = home.appendingPathComponent("backgrounds", isDirectory: true)
    static let beautiful = home.appendingPathComponent("beautiful", isDirectory: true)

    static let logs: URL = {
        if ProcessInfo.processInfo.environment["DUFFALO_KIOSK_HOME"] != nil {
            return home.appendingPathComponent("logs", isDirectory: true)
        }
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/\(appName)", isDirectory: true)
    }()

    static let logFile = logs.appendingPathComponent("kiosk.log")

    /// The page's files: inside the app bundle when built with build.sh; the repo root when
    /// run with `swift run` during development.
    static let web: URL = {
        if let override = ProcessInfo.processInfo.environment["DUFFALO_KIOSK_WEB"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Web", isDirectory: true),
           FileManager.default.fileExists(atPath: bundled.appendingPathComponent("index.html").path) {
            return bundled
        }
        // Sources/DuffaloKiosk/Paths.swift -> repo root
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }()

    static func ensureDirectories() {
        for dir in [home, cache, backgrounds, beautiful, logs] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

private let logQueue = DispatchQueue(label: "duffalo.kiosk.log")
private let logMaxBytes = 5 * 1024 * 1024

/// Appends a timestamped line to the log, keeping one previous generation so an unattended
/// display can run for months without filling the disk.
func log(_ message: String) {
    let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
    logQueue.async {
        let file = Paths.logFile
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int, size > logMaxBytes {
            let previous = file.appendingPathExtension("1")
            try? fm.removeItem(at: previous)
            try? fm.moveItem(at: file, to: previous)
        }
        if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }
    #if DEBUG
    FileHandle.standardError.write(Data(line.utf8))
    #endif
}
