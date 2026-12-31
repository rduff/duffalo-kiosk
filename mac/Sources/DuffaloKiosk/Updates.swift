import AppKit
import Observation

/// Asks GitHub whether a newer release is out: once a day if allowed, and whenever someone
/// chooses Check for Updates. A newer version is offered in the app menu and in Settings,
/// never as an alert over the display.
@MainActor @Observable
final class UpdateChecker {
    struct Release: Equatable {
        let version: String
        let page: URL
    }

    private(set) var available: Release?
    private(set) var checking = false
    @ObservationIgnored private var loop: Task<Void, Never>?

    nonisolated static let latestURL = "https://api.github.com/repos/rduff/duffalo-kiosk/releases/latest"
    nonisolated static let releasesPage = URL(string: "https://github.com/rduff/duffalo-kiosk/releases")!

    /// nil when running from `swift build`, which has no version to compare.
    static var current: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }

    /// Checks now and then once a day, while `enabled` is true.
    func schedule(enabled: Bool) {
        loop?.cancel()
        loop = nil
        guard enabled, Self.current != nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check(showResult: false)
                try? await Task.sleep(for: .seconds(24 * 3600))
            }
        }
    }

    func check(showResult: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            let release = try await Self.latest()
            if let release, let current = Self.current, Self.isNewer(release.version, than: current) {
                if available != release { log("version \(release.version) is available") }
                available = release
            } else {
                available = nil
            }
            if showResult { report() }
        } catch {
            log("could not check for updates: \(error.localizedDescription)")
            if showResult {
                let alert = NSAlert()
                alert.messageText = "Couldn't check for updates"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    private func report() {
        let alert = NSAlert()
        if let available {
            alert.messageText = "Duffalo Kiosk \(available.version) is available"
            alert.informativeText = "You have \(Self.current ?? "an earlier version"). Download the new version, then replace the app in your Applications folder."
            alert.addButton(withTitle: "Download")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(available.page) }
        } else {
            alert.messageText = "Duffalo Kiosk is up to date"
            alert.informativeText = "Version \(Self.current ?? "dev") is the latest."
            alert.runModal()
        }
    }

    /// The newest published release; nil before the first one.
    nonisolated static func latest() async throws -> Release? {
        let data: Data
        do {
            data = try await Feeds.get(latestURL, accept: "application/vnd.github+json")
        } catch let error as Feeds.FetchError where error.status == 404 {
            return nil
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else { return nil }
        let page = (json["html_url"] as? String).flatMap(URL.init(string:)) ?? releasesPage
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, page: page)
    }

    /// Compares dotted version numbers: 1.10 is newer than 1.9.
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }, b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
