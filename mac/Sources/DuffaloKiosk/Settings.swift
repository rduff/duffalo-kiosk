import Foundation
import Observation

/// The same settings the Node server reads from ~/.kiosk-settings.json, plus the app's own
/// options under `app`. The page reads everything but `app` from /kiosk/settings.
struct KioskSettings: Codable, Equatable, Sendable {
    var layout = "auto"             // auto, wide, compact or portrait
    var textScale = 1.0
    var panels = Panels()
    var controls = Controls()
    var app = AppOptions()

    struct Panels: Codable, Equatable, Sendable {
        var background = Background()
        var calendar = Toggle()
        var clock = Clock()
        var weather = Weather()
        var history = Toggle()
        var quotes = Toggle()
        // Saves charts from informationisbeautiful.net with a headless browser, which the app
        // doesn't carry; it stays off here and shows only images already in its folder.
        var beautiful = Toggle(enabled: false)
    }

    struct Toggle: Codable, Equatable, Sendable {
        var enabled = true
    }

    struct Background: Codable, Equatable, Sendable {
        var enabled = true
        var source = "unsplash"     // unsplash, photos (an Apple Photos album) or folder
        var unsplashKey = ""        // never sent to the page
        var album: String?          // the album's Photos identifier
        var albumTitle: String?     // its name, to show in Settings if the album goes away
        var folder: String?
        var subfolders = true
        var interval = 10.0         // minutes per photo
        var fit = "fill"            // fill (crop to cover the screen) or fit (whole photo, blurred surround)
    }

    struct Clock: Codable, Equatable, Sendable {
        var enabled = true
        var hour12 = true
    }

    struct Weather: Codable, Equatable, Sendable {
        var enabled = true
        var location: String?       // "latitude,longitude"
        var place: String?          // the place's name, as found in Settings, for display
        var units = "imperial"      // imperial or metric
    }

    struct Controls: Codable, Equatable, Sendable {
        var news = true
        var newsFeed: String?       // the RSS or Atom feed the ☰ button lists; no feed, no button
    }

    /// Feeds offered in Settings. Any other RSS or Atom address works too.
    static let suggestedFeeds: [(name: String, url: String)] = [
        ("NPR", "https://feeds.npr.org/1001/rss.xml"),
        ("BBC News", "https://feeds.bbci.co.uk/news/rss.xml"),
        ("The Guardian", "https://www.theguardian.com/international/rss"),
        ("The New York Times", "https://rss.nytimes.com/services/xml/rss/nyt/HomePage.xml"),
    ]

    var showsHeadlines: Bool { controls.news && !(controls.newsFeed ?? "").isEmpty }

    struct AppOptions: Codable, Equatable, Sendable {
        var display: String?        // the screen's name; nil or a missing screen means the main one
        var fullScreen = true
        var keepAwake = true
        var checkForUpdates = true
    }

    /// What the page gets: no app options and no keys.
    func forPage() -> Data {
        var copy = self
        copy.panels.background.unsplashKey = ""
        copy.controls.news = showsHeadlines
        guard let data = try? JSONEncoder().encode(copy),
              var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Data("{}".utf8) }
        dict.removeValue(forKey: "app")
        return (try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    /// Reads a settings file that may hold only some keys: the rest come from the defaults,
    /// as in the Node server. A missing or broken file gives the defaults.
    static func load(from url: URL) -> KioskSettings {
        guard let fileData = try? Data(contentsOf: url) else { return KioskSettings() }
        do {
            let file = try JSONSerialization.jsonObject(with: fileData)
            let defaults = try JSONSerialization.jsonObject(with: JSONEncoder().encode(KioskSettings()))
            let merged = merge(defaults, file)
            return try JSONDecoder().decode(KioskSettings.self, from: JSONSerialization.data(withJSONObject: merged))
        } catch {
            log("could not read settings from \(url.path), using defaults: \(error.localizedDescription)")
            return KioskSettings()
        }
    }

    private static func merge(_ base: Any, _ over: Any) -> Any {
        guard let baseDict = base as? [String: Any], let overDict = over as? [String: Any] else { return over }
        var out = baseDict
        for (key, value) in overDict {
            if value is NSNull, baseDict[key] != nil, key != "location" { continue }
            out[key] = baseDict[key].map { merge($0, value) } ?? value
        }
        return out
    }

    func save(to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(self).write(to: url, options: .atomic)
        } catch {
            log("could not save settings to \(url.path): \(error.localizedDescription)")
        }
    }
}

/// The live settings. Every change is saved at once and reported to `onChange`.
@MainActor @Observable
final class SettingsStore {
    let file: URL
    var settings: KioskSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save(to: file)
            onChange?(oldValue, settings)
        }
    }
    @ObservationIgnored var onChange: ((KioskSettings, KioskSettings) -> Void)?

    init(file: URL = ProcessInfo.processInfo.environment["DUFFALO_KIOSK_SETTINGS"].map { URL(fileURLWithPath: $0) } ?? Paths.settingsFile) {
        self.file = file
        self.settings = KioskSettings.load(from: file)
    }
}
