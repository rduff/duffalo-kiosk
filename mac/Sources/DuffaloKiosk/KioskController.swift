import AppKit
import WebKit
import IOKit.pwr_mgt

/// Borderless windows can't take the keyboard unless they say so; the page needs it (Esc
/// closes its pop-ups).
final class KioskWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The kiosk window: the page in a web view, covering the chosen display (or in an ordinary
/// window when full screen is off). It also keeps the display awake, hides an idle cursor,
/// and reloads the page if it crashes or stops responding.
@MainActor
final class KioskController: NSObject, WKNavigationDelegate {
    private let store: SettingsStore
    private let schemeHandler: SchemeHandler
    private(set) var window: KioskWindow!
    private(set) var webView: WKWebView!

    private var sleepAssertion: IOPMAssertionID = 0
    private var lastActivity = Date()
    private var timers: [Timer] = []
    private var unansweredChecks = 0
    private var windowedFrame: NSRect?

    /// Fires once the page has loaded, and a fixed window size; both for the self-test.
    var onLoad: (() -> Void)?
    var forcedSize: NSSize?

    init(store: SettingsStore, cache: FeedCache) {
        self.store = store
        self.schemeHandler = SchemeHandler(cache: cache, settings: { [store] in MainActor.assumeIsolated { store.settings } })
        super.init()
        schemeHandler.maxPixel = { [weak self] in
            MainActor.assumeIsolated {
                guard let screen = self?.window?.screen ?? NSScreen.main else { return 2560 }
                return Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor)
            }
        }
    }

    func show() {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: SchemeHandler.scheme)
        config.preferences.isElementFullscreenEnabled = true
        config.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.isInspectable = true // Safari's Develop menu can inspect the page
        webView.underPageBackgroundColor = .black

        window = KioskWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        window.title = Paths.appName
        window.backgroundColor = .black
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.managed, .fullScreenNone]
        window.acceptsMouseMovedEvents = true
        window.setFrameAutosaveName("")

        place()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        webView.load(URLRequest(url: SchemeHandler.pageURL))
        applyKeepAwake()

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.lastActivity = Date() }
            return event
        }
        timers.append(Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hideIdleCursor()
                self?.answerSnapshotRequest()
            }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkResponsive() }
        })
    }

    // MARK: - Display

    static func screens() -> [NSScreen] { NSScreen.screens }

    private func targetScreen() -> NSScreen {
        let wanted = store.settings.app.display
        return NSScreen.screens.first { $0.localizedName == wanted } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// Covers the chosen screen, or sits on it as a normal window. Runs again when displays
    /// are plugged in, unplugged or rearranged.
    func place() {
        guard let window else { return }
        let screen = targetScreen()
        if let forcedSize {
            window.styleMask = [.borderless]
            window.setFrame(NSRect(origin: screen.frame.origin, size: forcedSize), display: true)
            return
        }
        let fullScreen = store.settings.app.fullScreen
        if fullScreen {
            if window.styleMask.contains(.titled) { windowedFrame = window.frame }
            window.styleMask = [.borderless]
            window.setFrame(screen.frame, display: true)
            window.level = .normal
            // The screen with the menu bar is NSScreen.screens[0]. There the menu bar and Dock
            // hide, and come back when the pointer reaches the edge.
            // (Presentation options only apply while the app is frontmost.)
            NSApp.presentationOptions = screen == NSScreen.screens.first ? [.autoHideDock, .autoHideMenuBar] : []
        } else {
            NSApp.presentationOptions = []
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            let size = NSSize(width: min(1280, screen.visibleFrame.width), height: min(720, screen.visibleFrame.height))
            var frame = windowedFrame ?? NSRect(origin: .zero, size: size)
            if !screen.visibleFrame.intersects(frame) {
                frame.origin = NSPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.midY - size.height / 2)
                frame.size = size
            }
            window.setFrame(frame, display: true)
        }
    }

    func toggleFullScreen() {
        store.settings.app.fullScreen.toggle()
    }

    func reload() {
        log("reloading the page")
        webView.reloadFromOrigin()
    }

    // MARK: - Keep awake

    func applyKeepAwake() {
        let want = store.settings.app.keepAwake
        if want, sleepAssertion == 0 {
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     "Duffalo Kiosk is showing on the display" as CFString, &sleepAssertion)
            if result != kIOReturnSuccess { log("could not keep the display awake (\(result))"); sleepAssertion = 0 }
        } else if !want, sleepAssertion != 0 {
            IOPMAssertionRelease(sleepAssertion)
            sleepAssertion = 0
        }
    }

    // MARK: - Cursor

    private func hideIdleCursor() {
        guard store.settings.app.fullScreen, window?.isKeyWindow == true,
              Date().timeIntervalSince(lastActivity) > 3,
              let window, window.frame.contains(NSEvent.mouseLocation) else { return }
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    // MARK: - Diagnostics

    /// An unattended display is checked from another machine over ssh, where a screenshot
    /// only shows the desktop. Creating `snapshot-request.js` in the app's folder makes the
    /// app run that script in the page (its result goes to snapshot.json) and save what the
    /// page shows to snapshot.png. Local files only; nothing listens on the network.
    private func answerSnapshotRequest() {
        let request = Paths.home.appendingPathComponent("snapshot-request.js")
        guard let webView, let script = try? String(contentsOf: request, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: request)
        Task {
            let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
            let result: String
            do {
                let value = trimmed.isEmpty ? "{}" : try await webView.evaluateJavaScript(trimmed)
                result = value as? String ?? String(describing: value ?? "null")
            } catch {
                result = #"{"error": "\#(error.localizedDescription)"}"#
            }
            try? Data(result.utf8).write(to: Paths.home.appendingPathComponent("snapshot.json"))
            if let image = try? await webView.takeSnapshot(configuration: nil), let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: Paths.home.appendingPathComponent("snapshot.png"))
            }
            log("answered a snapshot request")
        }
    }

    // MARK: - Watchdog

    /// The page can wedge with a frozen but plausible picture on screen. Ask it something
    /// every minute; two unanswered checks in a row reload it.
    private func checkResponsive() {
        guard let webView, !webView.isLoading else { return }
        unansweredChecks += 1
        if unansweredChecks > 2 {
            log("page stopped responding; reloading")
            unansweredChecks = 0
            reload()
            return
        }
        webView.evaluateJavaScript("document.readyState") { [weak self] _, _ in
            MainActor.assumeIsolated { self?.unansweredChecks = 0 }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        log("the page's process ended; reloading")
        webView.reload()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        unansweredChecks = 0
        onLoad?()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        log("page failed to load: \(error.localizedDescription)")
    }

    /// Links in the page (a news story, say) open in the browser rather than replacing the
    /// kiosk; frames inside the page (the corner-button pages) load normally.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        // Only the kiosk page itself; any link it shows opens in the default browser.
        if url.scheme == SchemeHandler.scheme { return .allow }
        if action.navigationType == .linkActivated { NSWorkspace.shared.open(url) }
        return .cancel
    }
}
