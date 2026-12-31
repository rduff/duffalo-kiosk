import Foundation

/// The upstreams, ported from server.js. Each returns JSON in exactly the shape the page
/// already reads from the Node server.
enum Feeds {
    static let userAgent = "Duffalo-Kiosk/1.0 (https://github.com/rduff/duffalo-kiosk)"

    struct FetchError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func all() -> [FeedCache.Feed] {
        [
            .init(name: "history", ttl: 6 * 3600, dailyAt: (0, 0),
                  enabled: { $0.panels.history.enabled }, fetch: { _ in try await history() }),
            .init(name: "weather", ttl: 20 * 60,
                  enabled: { $0.panels.weather.enabled },
                  key: { "\($0.panels.weather.location ?? "")|\($0.panels.weather.units)" },
                  fetch: { try await weather($0.panels.weather) }),
            .init(name: "news", ttl: 15 * 60,
                  enabled: { $0.controls.news }, fetch: { _ in try await news() }),
            .init(name: "quotes", ttl: 24 * 3600, dailyAt: (0, 20), persist: false,
                  enabled: { $0.panels.quotes.enabled }, fetch: { _ in try quotes() }),
            .init(name: "backgrounds", ttl: 24 * 3600, dailyAt: (0, 20), persist: false, served: false,
                  enabled: { $0.panels.background.enabled && $0.panels.background.source == "unsplash" && !$0.panels.background.unsplashKey.isEmpty },
                  key: { $0.panels.background.unsplashKey },
                  fetch: { try await background(key: $0.panels.background.unsplashKey) }),
        ]
    }

    // MARK: - HTTP

    static func get(_ urlString: String, accept: String = "application/json", headers: [String: String] = [:]) async throws -> Data {
        guard let url = URL(string: urlString) else { throw FetchError("bad URL \(urlString)") }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw FetchError("\(url.host ?? urlString) returned \(status)") }
        return data
    }

    static func getJSON(_ urlString: String, headers: [String: String] = [:]) async throws -> [String: Any] {
        let data = try await get(urlString, accept: "application/geo+json, application/json", headers: headers)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FetchError("\(urlString) did not return a JSON object")
        }
        return json
    }

    static func encode(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    // MARK: - On this day

    static func history() async throws -> Data {
        let parts = Calendar.current.dateComponents([.month, .day], from: Date())
        let json = try await getJSON("https://api.wikimedia.org/feed/v1/wikipedia/en/onthisday/selected/\(parts.month!)/\(parts.day!)")
        guard let selected = json["selected"] as? [Any], !selected.isEmpty else { throw FetchError("no events for today") }
        log("Fetched history for \(parts.month!)/\(parts.day!)")
        return try encode(selected)
    }

    // MARK: - Weather (National Weather Service)

    static func weather(_ panel: KioskSettings.Weather) async throws -> Data {
        guard let location = panel.location, !location.isEmpty else {
            throw FetchError("no weather location set")
        }
        let coords = location.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard coords.count == 2 else { throw FetchError("weather location \"\(location)\" is not \"latitude,longitude\"") }
        // NWS redirects coordinates given to more than 4 decimal places.
        let point = try await getJSON(String(format: "https://api.weather.gov/points/%.4f,%.4f", coords[0], coords[1]))
        guard let props = point["properties"] as? [String: Any],
              let forecastURL = props["forecast"] as? String,
              let stationsURL = props["observationStations"] as? String,
              let zoneURL = props["forecastZone"] as? String else {
            throw FetchError("NWS has no forecast for \(location) (it covers the US only)")
        }
        let zone = zoneURL.split(separator: "/").last.map(String.init) ?? ""
        // NWS writes the forecast text in either unit system.
        let units = panel.units == "metric" ? "?units=si" : ""
        async let forecast = forecast(forecastURL + units)
        async let alerts = alerts("https://api.weather.gov/alerts/active/zone/\(zone)")
        async let conditions = observation(stationsURL)
        let result: [String: Any] = ["forecast": try await forecast, "alerts": (try? await alerts) ?? [], "conditions": try await conditions]
        if let city = ((props["relativeLocation"] as? [String: Any])?["properties"] as? [String: Any])?["city"] as? String {
            log("Fetched weather data for \(city)")
        }
        return try encode(result)
    }

    static func forecast(_ url: String) async throws -> [[String: Any]] {
        let json = try await getJSON(url)
        guard let periods = (json["properties"] as? [String: Any])?["periods"] as? [[String: Any]], !periods.isEmpty else {
            throw FetchError("forecast had no periods")
        }
        return periods.prefix(5).map {
            ["name": $0["name"] ?? "", "isDaytime": $0["isDaytime"] ?? true,
             "forecast": $0["detailedForecast"] ?? "", "shortForecast": $0["shortForecast"] ?? ""]
        }
    }

    static func alerts(_ url: String) async throws -> [[String: Any]] {
        let json = try await getJSON(url)
        return (json["features"] as? [[String: Any]] ?? []).compactMap { feature in
            guard let p = feature["properties"] as? [String: Any] else { return nil }
            return ["head": p["event"] ?? "", "desc": p["description"] ?? ""]
        }
    }

    /// NWS posts partial observations with no text between full reports: take the freshest
    /// one that has a description.
    static func observation(_ stationsURL: String) async throws -> Any {
        let stations = try await getJSON(stationsURL)
        guard let station = (stations["features"] as? [[String: Any]])?.first?["id"] as? String else {
            throw FetchError("no observation stations")
        }
        let obs = try await getJSON("\(station)/observations?limit=10")
        let features = obs["features"] as? [[String: Any]] ?? []
        let usable = features.first { (($0["properties"] as? [String: Any])?["textDescription"] as? String).map { !$0.isEmpty } ?? false }
        guard let pick = usable ?? features.first else { throw FetchError("no observations") }
        return pick
    }

    // MARK: - Headlines (RSS)

    static func news() async throws -> Data {
        let data = try await get("https://rss.nytimes.com/services/xml/rss/nyt/HomePage.xml",
                                 accept: "application/rss+xml, application/xml, text/xml")
        let parsed = RSSParser.parse(data)
        guard !parsed.items.isEmpty else { throw FetchError("the news feed had no items") }
        log("Fetched \(parsed.items.count) news items")
        return try encode([
            "title": parsed.title.isEmpty ? "News" : parsed.title,
            "fetchedAt": ISO8601DateFormatter().string(from: Date()),
            "items": parsed.items.prefix(30).map { $0 },
        ])
    }

    // MARK: - Quotations (bundled)

    nonisolated(unsafe) private static var allQuotes: [Any]?

    static func quotes() throws -> Data {
        if allQuotes == nil {
            let data = try Data(contentsOf: Paths.web.appendingPathComponent("quotes.json"))
            allQuotes = try JSONSerialization.jsonObject(with: data) as? [Any]
        }
        guard let all = allQuotes, !all.isEmpty else { throw FetchError("quotes.json is empty") }
        let picked = Array(all.shuffled().prefix(100))
        log("Selected \(picked.count) quotes from \(all.count) in the local collection")
        return try encode(picked)
    }

    // MARK: - Backgrounds (Unsplash)

    static func background(key: String) async throws -> Data {
        let photo = try await getJSON("https://api.unsplash.com/photos/random?query=nature&orientation=landscape",
                                      headers: ["Authorization": "Client-ID \(key)"])
        guard let id = photo["id"] as? String, let raw = (photo["urls"] as? [String: Any])?["raw"] as? String else {
            throw FetchError("Unsplash returned no photo")
        }
        let image = try await get("\(raw)&w=2560&fit=max&q=85", accept: "image/*")
        let dest = Paths.backgrounds.appendingPathComponent("\(id).jpg")
        try image.write(to: dest, options: .atomic)
        let who = ((photo["user"] as? [String: Any])?["name"] as? String) ?? "unknown"
        log("saved new background \(dest.lastPathComponent) (photo by \(who))")
        return try encode(["file": dest.lastPathComponent])
    }
}

/// Reads an RSS 2.0 feed into the items the news list shows.
final class RSSParser: NSObject, XMLParserDelegate {
    private(set) var title = ""
    private(set) var items: [[String: String]] = []
    private var item: [String: String]?
    private var text = ""
    private var inItem = false

    static func parse(_ data: Data) -> RSSParser {
        let delegate = RSSParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if name == "item" { inItem = true; item = [:] }
        if inItem, name == "media:content", item?["image"] == nil,
           attributes["medium"] == "image" || (attributes["type"] ?? "").hasPrefix("image/"),
           let url = attributes["url"] {
            item?["image"] = url
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        text += String(data: block, encoding: .utf8) ?? ""
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let clean = Self.clean(text)
        if inItem {
            if ["title", "link", "description", "pubDate"].contains(name) { item?[name] = clean }
            if name == "item", let done = item {
                items.append(["title": done["title"] ?? "", "link": done["link"] ?? "", "description": done["description"] ?? "",
                              "pubDate": done["pubDate"] ?? "", "image": done["image"] ?? ""].filter { $0.key != "image" || !$0.value.isEmpty })
                item = nil
                inItem = false
            }
        } else if name == "title", title.isEmpty {
            title = clean
        }
        text = ""
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
