import SwiftUI
import AppKit

@main
struct DuffaloKioskApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Settings {
            SettingsView(store: delegate.store, updates: delegate.updates)
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                if let release = delegate.updates.available {
                    Button("Download Version \(release.version)…") { NSWorkspace.shared.open(release.page) }
                }
                Button("Check for Updates…") { Task { await delegate.updates.check(showResult: true) } }
                    .disabled(UpdateChecker.current == nil)
            }
            CommandMenu("Display") {
                Button("Reload") { delegate.kiosk?.reload() }
                    .keyboardShortcut("r")
                Button("Fill the Display") { delegate.kiosk?.toggleFullScreen() }
                    .keyboardShortcut("f", modifiers: [.control, .command])
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store: SettingsStore
    let cache: FeedCache
    let updates = UpdateChecker()
    private(set) var kiosk: KioskController?
    private var ticker: Task<Void, Never>?
    private var reloadTask: Task<Void, Never>?

    override init() {
        Paths.ensureDirectories()
        store = SettingsStore()
        cache = FeedCache(feeds: Feeds.all(), settings: store.settings)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("starting \(Paths.appName) \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"); page files in \(Paths.web.path)")
        Task.detached(priority: .background) { PhotoSources.pruneCache() }
        let kiosk = KioskController(store: store, cache: cache)
        self.kiosk = kiosk
        store.onChange = { [weak self] old, new in self?.settingsChanged(from: old, to: new) }

        if SettingsSnapshot.runIfAsked(store: store) { return }
        if CommandLine.arguments.contains("--photos-report") {
            Task { _ = await PhotosReport.runIfAsked() }
            return
        }
        if let test = SelfTest(arguments: CommandLine.arguments) {
            test.run(kiosk: kiosk)
        } else {
            kiosk.show()
            updates.schedule(enabled: store.settings.app.checkForUpdates)
        }

        // Warm every feed now, then keep them warm.
        ticker = Task { [cache] in
            while !Task.isCancelled {
                await cache.tick()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon brings the display back if its window was closed or minimized.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        kiosk?.window?.makeKeyAndOrderFront(nil)
        return true
    }

    private func settingsChanged(from old: KioskSettings, to new: KioskSettings) {
        Task { [cache] in
            await cache.update(settings: new)
            await cache.tick()
        }
        if old.app != new.app {
            kiosk?.place()
            kiosk?.applyKeepAwake()
        }
        if old.app.checkForUpdates != new.app.checkForUpdates { updates.schedule(enabled: new.app.checkForUpdates) }
        // The page reads its settings once; reload it, after a pause so a run of edits (typing
        // a location, dragging the text-size slider) reloads it once.
        var pageOld = old, pageNew = new
        pageOld.app = .init(); pageNew.app = .init()
        guard pageOld != pageNew else { return }
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            self?.kiosk?.reload()
        }
    }
}
