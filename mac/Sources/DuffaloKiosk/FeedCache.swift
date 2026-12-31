import Foundation

/// Each feed keeps its last good payload (JSON, as the page expects it) on disk, refreshes on
/// its own schedule and retries with backoff, so a dead upstream degrades to stale data rather
/// than to nothing. The same design as the Node server's cache.
actor FeedCache {
    struct Feed: Sendable {
        let name: String
        let ttl: TimeInterval
        /// Also stale once this time of day has passed since the last fetch (date-specific
        /// feeds turn over just after midnight). No timers, so an early-firing timer can't
        /// run a day's task twice.
        var dailyAt: (hour: Int, minute: Int)? = nil
        var persist = true
        /// Exposed to the page at /kiosk/<name>; the others only download files.
        var served = true
        let enabled: @Sendable (KioskSettings) -> Bool
        /// The settings the payload depends on; a change refetches at once.
        var key: @Sendable (KioskSettings) -> String = { _ in "" }
        let fetch: @Sendable (KioskSettings) async throws -> Data
    }

    private struct State {
        var value: Data?
        var fetchedAt: Date?
        var fetchedKey = ""
        var failures = 0
        var nextAttempt = Date.distantPast
        var inflight: Task<Data?, Never>?
    }

    private struct Saved: Codable {
        var fetchedAt: Date
        var key: String
    }

    private let feeds: [String: Feed]
    private var state: [String: State] = [:]
    private var settings: KioskSettings

    private static let retryMin: TimeInterval = 30
    private static let retryMax: TimeInterval = 30 * 60

    init(feeds: [Feed], settings: KioskSettings) {
        self.feeds = Dictionary(uniqueKeysWithValues: feeds.map { ($0.name, $0) })
        self.settings = settings
        for feed in feeds where feed.persist {
            var restored = State()
            let meta = Paths.cache.appendingPathComponent("\(feed.name).meta.json")
            if let data = try? Data(contentsOf: meta), let saved = try? JSONDecoder().decode(Saved.self, from: data),
               let value = try? Data(contentsOf: Paths.cache.appendingPathComponent("\(feed.name).json")) {
                restored.value = value
                restored.fetchedAt = saved.fetchedAt
                restored.fetchedKey = saved.key
                log("restored \(feed.name) from disk (\(Int(-saved.fetchedAt.timeIntervalSinceNow / 60))m old)")
            }
            state[feed.name] = restored
        }
    }

    func update(settings: KioskSettings) {
        self.settings = settings
    }

    private func isStale(_ feed: Feed, _ s: State, now: Date = Date()) -> Bool {
        guard let fetchedAt = s.fetchedAt else { return true }
        if feed.key(settings) != s.fetchedKey { return true }
        if now.timeIntervalSince(fetchedAt) >= feed.ttl { return true }
        if let daily = feed.dailyAt,
           let mark = Calendar.current.date(bySettingHour: daily.hour, minute: daily.minute, second: 0, of: now),
           mark <= now, fetchedAt < mark { return true }
        return false
    }

    private func isDue(_ feed: Feed) -> Bool {
        let s = state[feed.name] ?? State()
        guard isStale(feed, s) else { return false }
        // A settings change lifts any backoff: the old failures were for other settings.
        if s.fetchedAt != nil, feed.key(settings) != s.fetchedKey { return true }
        return Date() >= s.nextAttempt
    }

    /// Serves what we have and refreshes behind it; only waits when there is nothing yet.
    func get(_ name: String) async -> Data? {
        guard let feed = feeds[name], feed.served else { return nil }
        if isDue(feed) {
            if state[name]?.value != nil { _ = refresh(feed) } else { return await refresh(feed).value }
        }
        return state[name]?.value
    }

    func isServed(_ name: String) -> Bool { feeds[name]?.served == true }

    /// Keeps enabled feeds warm even when nothing asks for them, so a panel heals itself
    /// after an outage instead of waiting for the next page load.
    func tick() async {
        let due = feeds.values.filter { $0.enabled(settings) && isDue($0) }
        await withTaskGroup(of: Void.self) { group in
            for feed in due {
                let task = refresh(feed)
                group.addTask { _ = await task.value }
            }
        }
    }

    /// Collapses concurrent refreshes of one feed into one upstream call.
    private func refresh(_ feed: Feed) -> Task<Data?, Never> {
        if let inflight = state[feed.name]?.inflight { return inflight }
        let snapshot = settings
        let task = Task<Data?, Never> {
            let key = feed.key(snapshot)
            do {
                let value = try await feed.fetch(snapshot)
                self.succeeded(feed, value: value, key: key)
            } catch {
                self.failed(feed, error: error)
            }
            return self.state[feed.name]?.value
        }
        state[feed.name, default: State()].inflight = task
        return task
    }

    private func succeeded(_ feed: Feed, value: Data, key: String) {
        var s = state[feed.name] ?? State()
        s.value = value
        s.fetchedAt = Date()
        s.fetchedKey = key
        s.failures = 0
        s.nextAttempt = .distantPast
        s.inflight = nil
        state[feed.name] = s
        if feed.persist, let fetchedAt = s.fetchedAt {
            try? value.write(to: Paths.cache.appendingPathComponent("\(feed.name).json"), options: .atomic)
            try? JSONEncoder().encode(Saved(fetchedAt: fetchedAt, key: key))
                .write(to: Paths.cache.appendingPathComponent("\(feed.name).meta.json"), options: .atomic)
        }
        log("refreshed \(feed.name)")
    }

    private func failed(_ feed: Feed, error: Error) {
        var s = state[feed.name] ?? State()
        s.failures += 1
        let wait = min(Self.retryMin * pow(2, Double(s.failures - 1)), Self.retryMax)
        s.nextAttempt = Date().addingTimeInterval(wait)
        s.inflight = nil
        state[feed.name] = s
        log("refresh of \(feed.name) failed (attempt \(s.failures), retrying in \(Int(wait))s): \(error.localizedDescription)")
    }

    func health() -> Data {
        var feedsOut: [String: Any] = [:]
        for feed in feeds.values {
            let s = state[feed.name] ?? State()
            feedsOut[feed.name] = [
                "enabled": feed.enabled(settings),
                "age": s.fetchedAt.map { Int(-$0.timeIntervalSinceNow) as Any } ?? NSNull(),
                "stale": isStale(feed, s),
                "failures": s.failures,
                "empty": s.value == nil,
            ]
        }
        return (try? JSONSerialization.data(withJSONObject: ["status": "ok", "feeds": feedsOut], options: [.sortedKeys])) ?? Data()
    }
}
