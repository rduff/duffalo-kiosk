import Foundation

/// Weather outside the US, from Open-Meteo (free, no key; credit required, CC BY 4.0).
/// Open-Meteo gives numbers, not words, so this writes short forecasts in the style of the
/// National Weather Service's and returns them in the shape the page reads from NWS.
enum OpenMeteo {
    static let credit = ["text": "Weather data by Open-Meteo.com", "link": "https://open-meteo.com/"]

    static func weather(latitude: Double, longitude: Double, metric: Bool) async throws -> [String: Any] {
        // Always metric: the page converts current conditions itself, as it does for NWS.
        let url = String(format: "https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f", latitude, longitude)
            + "&current=temperature_2m,relative_humidity_2m,weather_code,wind_speed_10m,wind_direction_10m,wind_gusts_10m,is_day"
            + "&hourly=temperature_2m,weather_code,precipitation_probability,wind_speed_10m,wind_direction_10m"
            + "&timezone=auto&forecast_days=4"
        let json = try await Feeds.getJSON(url)
        guard let current = json["current"] as? [String: Any], let hourly = json["hourly"] as? [String: Any],
              let now = current["time"] as? String else { throw Feeds.FetchError("Open-Meteo returned no forecast") }
        let periods = forecast(hourly: hourly, now: now, metric: metric)
        guard !periods.isEmpty else { throw Feeds.FetchError("Open-Meteo returned no hourly forecast") }
        log("Fetched weather data from Open-Meteo for \(String(format: "%.2f,%.2f", latitude, longitude))")
        return ["forecast": periods, "alerts": [], "conditions": conditions(current), "credit": credit]
    }

    // MARK: - Current conditions, as an NWS observation

    static func conditions(_ c: [String: Any]) -> [String: Any] {
        let isDay = (c["is_day"] as? Int ?? 1) == 1
        let code = c["weather_code"] as? Int ?? -1
        func value(_ key: String) -> [String: Any] { ["value": c[key] ?? NSNull()] }
        return ["properties": [
            "textDescription": precipitation(code)?.capitalizedFirst ?? sky(code, isDay: isDay),
            "isDaytime": isDay,
            "temperature": value("temperature_2m"),
            "relativeHumidity": value("relative_humidity_2m"),
            "windSpeed": value("wind_speed_10m"),
            "windDirection": value("wind_direction_10m"),
            "windGust": value("wind_gusts_10m"),
        ]]
    }

    // MARK: - Forecast periods

    /// Day periods run 6 am to 6 pm and nights 6 pm to 6 am, as in NWS forecasts. The first
    /// period is what's left of the current one.
    static func forecast(hourly: [String: Any], now: String, metric: Bool) -> [[String: Any]] {
        let times = hourly["time"] as? [String] ?? []
        let temps = hourly["temperature_2m"] as? [Any] ?? []
        let codes = hourly["weather_code"] as? [Any] ?? []
        let pops = hourly["precipitation_probability"] as? [Any] ?? []
        let speeds = hourly["wind_speed_10m"] as? [Any] ?? []
        let dirs = hourly["wind_direction_10m"] as? [Any] ?? []
        let currentHour = String(now.prefix(13))            // "2026-12-31T15"
        let today = String(now.prefix(10))

        struct Group { var key: String; var day: String; var isDay: Bool; var firstHour: Int; var indices: [Int] }
        var groups: [Group] = []
        for (i, time) in times.enumerated() where time.count >= 13 && String(time.prefix(13)) >= currentHour {
            let date = String(time.prefix(10)), hour = Int(time.dropFirst(11).prefix(2)) ?? 0
            let isDay = (6..<18).contains(hour)
            let day = hour < 6 ? shift(date, by: -1) : date      // after midnight is still the night before
            let key = "\(day)|\(isDay)"
            if groups.last?.key == key { groups[groups.count - 1].indices.append(i) }
            else {
                if groups.count == 5 { break }
                groups.append(Group(key: key, day: day, isDay: isDay, firstHour: hour, indices: [i]))
            }
        }

        return groups.map { g in
            let t = g.indices.compactMap { number(temps, $0) }
            let c = g.indices.compactMap { number(codes, $0).map { Int($0) } }
            let pop = Int(g.indices.compactMap { number(pops, $0) }.max() ?? 0)
            let wind = g.indices.compactMap { number(speeds, $0) }.max() ?? 0
            let dir = meanDirection(g.indices.compactMap { number(dirs, $0) })
            let name: String
            if g.isDay { name = g.day == today ? (g.firstHour < 12 ? "Today" : "This Afternoon") : weekday(g.day) }
            else if g.day == today { name = "Tonight" }
            else if g.day < today { name = "Overnight" }
            else { name = weekday(g.day) + " Night" }
            let temp = g.isDay ? t.max() : t.min()
            let (short, text) = describe(codes: c, pop: pop, isDay: g.isDay, temp: temp, wind: wind, direction: dir, metric: metric)
            return ["name": name, "isDaytime": g.isDay, "forecast": text, "shortForecast": short]
        }
    }

    /// The period's weather in words: (a short form for choosing the icon, the full forecast).
    static func describe(codes: [Int], pop: Int, isDay: Bool, temp: Double?, wind: Double, direction: Double?, metric: Bool) -> (String, String) {
        // Rain or snow counts if it's forecast for at least two hours; the most severe wins.
        // So does a brief shower when the chance is high.
        let wetCodes = codes.filter { precipitation($0) != nil }
        let wet = Dictionary(grouping: wetCodes, by: { $0 }).filter { $0.value.count >= 2 }.keys.max() ?? (pop >= 40 ? wetCodes.max() : nil)
        // The sky is whatever is most common, ties going to the cloudier.
        let dry = codes.filter { precipitation($0) == nil }
        let skyCode = Dictionary(grouping: dry, by: { $0 }).max { a, b in (a.value.count, a.key) < (b.value.count, b.key) }?.key
            ?? (codes.contains { $0 >= 51 } ? 3 : 0)
        let skyText = sky(skyCode, isDay: isDay)

        var sentences: [String] = []
        var short = skyText
        if let wet, let what = precipitation(wet), pop >= 20 {
            let phrase: String
            switch pop {
            case ..<55: phrase = "A chance of \(what)"
            case ..<75: phrase = "\(what.capitalizedFirst) likely"
            default: phrase = what.capitalizedFirst
            }
            sentences.append(phrase + ".")
            short = phrase
        }
        if let temp {
            let shown = Int((metric ? temp : temp * 9 / 5 + 32).rounded())
            sentences.append("\(skyText), with a \(isDay ? "high near" : "low around") \(shown).")
        } else {
            sentences.append("\(skyText).")
        }
        let speed = Int((metric ? wind : wind * 0.621371).rounded())
        if wind < 8 { sentences.append("Light wind.") }
        else {
            let from = direction.map { compass($0) + " wind" } ?? "Wind"
            sentences.append("\(from) around \(speed) \(metric ? "km/h" : "mph").")
        }
        if pop >= 20 { sentences.append("Chance of precipitation is \(pop)%.") }
        return (short, sentences.joined(separator: " "))
    }

    // MARK: - Words for WMO weather codes

    /// Rain, snow and storms, in lowercase; nil for a dry code.
    static func precipitation(_ code: Int) -> String? {
        switch code {
        case 51, 53, 55: return "drizzle"
        case 56, 57: return "freezing drizzle"
        case 61, 63: return "rain"
        case 65: return "heavy rain"
        case 66, 67: return "freezing rain"
        case 71, 73, 77: return "snow"
        case 75: return "heavy snow"
        case 80, 81: return "rain showers"
        case 82: return "heavy rain showers"
        case 85, 86: return "snow showers"
        case 95: return "thunderstorms"
        case 96, 99: return "thunderstorms with hail"
        default: return nil
        }
    }

    static func sky(_ code: Int, isDay: Bool) -> String {
        switch code {
        case 0: return isDay ? "Sunny" : "Clear"
        case 1: return isDay ? "Mostly sunny" : "Mostly clear"
        case 2: return "Partly cloudy"
        case 45, 48: return "Foggy"
        default: return "Cloudy"
        }
    }

    // MARK: - Helpers

    static func number(_ array: [Any], _ i: Int) -> Double? {
        i < array.count ? (array[i] as? NSNumber)?.doubleValue : nil
    }

    /// Wind directions average around the circle, not along a line (350° and 10° make 0°).
    static func meanDirection(_ degrees: [Double]) -> Double? {
        guard !degrees.isEmpty else { return nil }
        let x = degrees.map { cos($0 * .pi / 180) }.reduce(0, +), y = degrees.map { sin($0 * .pi / 180) }.reduce(0, +)
        guard abs(x) + abs(y) > 0.001 else { return nil }
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Where the wind comes from, as NWS writes it ("Northwest wind").
    static func compass(_ degrees: Double) -> String {
        let names = ["North", "Northeast", "East", "Southeast", "South", "Southwest", "West", "Northwest"]
        return names[Int((degrees / 45).rounded()) % 8]
    }

    /// Dates here are the forecast location's calendar days, handled as UTC so no time zone
    /// shifts them.
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = format
        return f
    }

    static func shift(_ day: String, by days: Int) -> String {
        let f = formatter("yyyy-MM-dd")
        guard let date = f.date(from: day) else { return day }
        return f.string(from: date.addingTimeInterval(Double(days) * 86_400))
    }

    static func weekday(_ day: String) -> String {
        guard let date = formatter("yyyy-MM-dd").date(from: day) else { return day }
        return formatter("EEEE").string(from: date)
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
