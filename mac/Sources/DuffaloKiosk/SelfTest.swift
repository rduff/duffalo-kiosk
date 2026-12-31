import AppKit
import WebKit
import SwiftUI

/// `DuffaloKiosk --self-test out.png [--size 1920x1080] [--wait 8] [--probe probe.js]`
/// renders the page at a given size, prints what the probe script returns (as JSON) and
/// writes a screenshot, then quits. For checking a build without a person at the screen.
@MainActor
struct SelfTest {
    let output: URL
    var size = NSSize(width: 1920, height: 1080)
    var wait: Double = 8
    var probe: String?

    init?(arguments: [String]) {
        guard let index = arguments.firstIndex(of: "--self-test"), index + 1 < arguments.count else { return nil }
        output = URL(fileURLWithPath: arguments[index + 1])
        func value(_ flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        if let s = value("--size") {
            let parts = s.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { size = NSSize(width: parts[0], height: parts[1]) }
        }
        if let w = value("--wait").flatMap(Double.init) { wait = w }
        if let p = value("--probe") { probe = try? String(contentsOfFile: p, encoding: .utf8) }
    }

    func run(kiosk: KioskController) {
        kiosk.forcedSize = size
        var done = false
        kiosk.onLoad = { [self] in
            guard !done else { return }
            done = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(wait))
                await finish(kiosk.webView)
            }
        }
        kiosk.show()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(wait + 60))
            FileHandle.standardError.write(Data("self-test timed out\n".utf8))
            exit(1)
        }
    }

    private func finish(_ webView: WKWebView) async {
        if let probe {
            do {
                let result = try await webView.evaluateJavaScript(probe)
                print(result as? String ?? String(describing: result ?? "null"))
            } catch {
                print("probe failed: \(error)")
            }
        }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(size.width))
        do {
            let image = try await webView.takeSnapshot(configuration: config)
            guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { throw Feeds.FetchError("no image") }
            try png.write(to: output)
            print("wrote \(output.path)")
            exit(0)
        } catch {
            print("snapshot failed: \(error)")
            exit(1)
        }
    }
}

/// `DuffaloKiosk --settings-snapshot dir` draws each Settings tab to dir/settings-<tab>.png
/// and quits.
@MainActor
enum SettingsSnapshot {
    static func runIfAsked(store: SettingsStore) -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--settings-snapshot"), i + 1 < args.count else { return false }
        let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        let tabs: [(String, AnyView)] = [
            ("general", AnyView(GeneralTab(store: store))),
            ("panels", AnyView(PanelsTab(store: store))),
            ("buttons", AnyView(ButtonsTab(store: store))),
        ]
        for (name, view) in tabs {
            let host = NSHostingView(rootView: view.frame(width: 520).fixedSize(horizontal: false, vertical: true))
            let size = host.fittingSize
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            let url = dir.appendingPathComponent("settings-\(name).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            print("wrote \(url.path)")
        }
        exit(0)
    }
}
