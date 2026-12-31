import SwiftUI
import ServiceManagement
import Photos
import MapKit

struct SettingsView: View {
    @Bindable var store: SettingsStore
    var updates: UpdateChecker

    var body: some View {
        TabView {
            GeneralTab(store: store, updates: updates).tabItem { Label("General", systemImage: "display") }
            PanelsTab(store: store).tabItem { Label("Panels", systemImage: "square.grid.2x2") }
            HeadlinesTab(store: store).tabItem { Label("Headlines", systemImage: "newspaper") }
        }
        .frame(width: 520)
        .padding(.vertical, 8)
    }
}

struct GeneralTab: View {
    @Bindable var store: SettingsStore
    var updates: UpdateChecker
    @State private var screens: [String] = NSScreen.screens.map(\.localizedName)
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                Picker("Display", selection: $store.settings.app.display) {
                    Text("Main display").tag(String?.none)
                    ForEach(screens, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                Toggle("Fill the display", isOn: $store.settings.app.fullScreen)
                Toggle("Keep the display awake", isOn: $store.settings.app.keepAwake)
                Toggle("Open at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, on in setOpenAtLogin(on) }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }
            Section {
                Picker("Layout", selection: $store.settings.layout) {
                    Text("Fit the screen's shape").tag("auto")
                    Text("Wide").tag("wide")
                    Text("Compact").tag("compact")
                    Text("Portrait").tag("portrait")
                }
                LabeledContent("Text size") {
                    HStack {
                        Slider(value: $store.settings.textScale, in: 0.75...1.5, step: 0.05)
                        Text("\(Int((store.settings.textScale * 100).rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
            }
            Section {
                Toggle("Check for updates", isOn: $store.settings.app.checkForUpdates)
                if let release = updates.available {
                    LabeledContent("Version \(release.version) is available") {
                        Button("Download…") { NSWorkspace.shared.open(release.page) }
                    }
                }
            } footer: {
                Text("Once a day, the app asks GitHub whether a newer version is out. You have version \(UpdateChecker.current ?? "dev").")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens.map(\.localizedName)
        }
    }

    private func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Couldn't change this: \(error.localizedDescription)"
            openAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

struct PanelsTab: View {
    @Bindable var store: SettingsStore

    var body: some View {
        Form {
            Section("Show") {
                Toggle("Date", isOn: $store.settings.panels.calendar.enabled)
                Toggle("Clock", isOn: $store.settings.panels.clock.enabled)
                Toggle("Weather", isOn: $store.settings.panels.weather.enabled)
                Toggle("Quotations", isOn: $store.settings.panels.quotes.enabled)
                Toggle("This day in history", isOn: $store.settings.panels.history.enabled)
                Toggle("Photo backdrop", isOn: $store.settings.panels.background.enabled)
                Toggle("Beautiful News charts", isOn: $store.settings.panels.beautiful.enabled)
            }
            Section("Clock") {
                Toggle("24-hour time", isOn: Binding(get: { !store.settings.panels.clock.hour12 },
                                                     set: { store.settings.panels.clock.hour12 = !$0 }))
            }
            WeatherSection(store: store)
            BackdropSection(store: store)
        }
        .formStyle(.grouped)
    }
}

/// The forecast's location, found by name (or typed as coordinates), and its units.
struct WeatherSection: View {
    @Bindable var store: SettingsStore
    @State private var query = ""
    @State private var results: [Place] = []
    @State private var message: String?

    struct Place: Identifiable, Hashable {
        let id = UUID()
        let name: String
        let detail: String
        let latitude: Double
        let longitude: Double
    }

    private var weather: KioskSettings.Weather { store.settings.panels.weather }

    var body: some View {
        Section {
            LabeledContent("Location") {
                Text(weather.place ?? weather.location ?? "Not set")
                    .foregroundStyle(weather.location == nil ? .secondary : .primary)
            }
            TextField("Find", text: $query, prompt: Text("A city or address"))
                .onSubmit { Task { await search() } }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            ForEach(results) { place in
                Button { choose(place) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(place.name)
                        if !place.detail.isEmpty { Text(place.detail).font(.caption).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Picker("Units", selection: $store.settings.panels.weather.units) {
                Text("°F, mph").tag("imperial")
                Text("°C, km/h").tag("metric")
            }
        } header: {
            Text("Weather")
        } footer: {
            Text("Forecasts come from the US National Weather Service in the US and from Open-Meteo everywhere else. You can also type coordinates, such as 51.5072, -0.1276.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        results = []
        message = nil
        guard !text.isEmpty else { return }
        // Coordinates are used as typed.
        let numbers = text.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        if numbers.count == 2, (-90...90).contains(numbers[0]), (-180...180).contains(numbers[1]) {
            choose(Place(name: String(format: "%.4f, %.4f", numbers[0], numbers[1]), detail: "", latitude: numbers[0], longitude: numbers[1]), named: false)
            return
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.resultTypes = .address
        do {
            let response = try await MKLocalSearch(request: request).start()
            results = response.mapItems.prefix(6).map { item in
                let mark = item.placemark
                let detail = [mark.administrativeArea, mark.country].compactMap { $0 }.filter { $0 != item.name }
                return Place(name: item.name ?? mark.locality ?? text, detail: detail.joined(separator: ", "),
                             latitude: mark.coordinate.latitude, longitude: mark.coordinate.longitude)
            }
            if results.isEmpty { message = "No places found." }
        } catch {
            message = "No places found."
        }
    }

    private func choose(_ place: Place, named: Bool = true) {
        store.settings.panels.weather.location = String(format: "%.4f,%.4f", place.latitude, place.longitude)
        store.settings.panels.weather.place = named ? [place.name, place.detail].filter { !$0.isEmpty }.joined(separator: ", ") : nil
        results = []
        query = ""
        message = nil
    }
}

/// The feed the ☰ button lists: one of the suggestions, any other RSS or Atom feed, or none.
struct HeadlinesTab: View {
    @Bindable var store: SettingsStore
    @State private var otherChosen = false
    @State private var custom = ""

    private static let none = "", other = "other"

    private var choice: Binding<String> {
        Binding(get: {
            if otherChosen { return Self.other }
            guard let feed = store.settings.controls.newsFeed, !feed.isEmpty else { return Self.none }
            return KioskSettings.suggestedFeeds.contains { $0.url == feed } ? feed : Self.other
        }, set: { value in
            otherChosen = value == Self.other
            switch value {
            case Self.none: store.settings.controls.newsFeed = nil
            case Self.other: store.settings.controls.newsFeed = custom.isEmpty ? nil : custom
            default: store.settings.controls.newsFeed = value
            }
        })
    }

    var body: some View {
        Form {
            Section {
                Picker("Headlines from", selection: choice) {
                    Text("None").tag(Self.none)
                    ForEach(KioskSettings.suggestedFeeds, id: \.url) { Text($0.name).tag($0.url) }
                    Divider()
                    Text("Another feed…").tag(Self.other)
                }
                if choice.wrappedValue == Self.other {
                    TextField("Feed address", text: $custom, prompt: Text("https://…"))
                        .onSubmit(saveCustom)
                }
            } footer: {
                Text("The ☰ button in the corner of the display lists the latest headlines from this feed. Any RSS or Atom feed works. With none, there's no button.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            let feed = store.settings.controls.newsFeed ?? ""
            if !feed.isEmpty, !KioskSettings.suggestedFeeds.contains(where: { $0.url == feed }) {
                custom = feed
                otherChosen = true
            }
        }
        .onDisappear { if otherChosen { saveCustom() } }
    }

    private func saveCustom() {
        let trimmed = custom.trimmingCharacters(in: .whitespaces)
        store.settings.controls.newsFeed = trimmed.isEmpty ? nil : trimmed
    }
}

/// Where the backdrop's photos come from, and how they're shown.
struct BackdropSection: View {
    @Bindable var store: SettingsStore
    @State private var access = PhotoLibrary.status
    @State private var albums: [PhotoLibrary.Album] = []

    private var background: Binding<KioskSettings.Background> { $store.settings.panels.background }

    var body: some View {
        Section {
            Picker("Photos from", selection: background.source) {
                Text("Unsplash (a new photo each day)").tag("unsplash")
                Text("An album in Photos").tag("photos")
                Text("A folder").tag("folder")
            }
            switch store.settings.panels.background.source {
            case "photos": photosOptions
            case "folder": folderOptions
            default: SecureField("Unsplash access key", text: background.unsplashKey)
            }
            Picker("Change photo every", selection: background.interval) {
                ForEach([1.0, 2, 5, 10, 15, 30, 60], id: \.self) { minutes in
                    Text(minutes == 1 ? "minute" : "\(Int(minutes)) minutes").tag(minutes)
                }
            }
            Picker("Show each photo", selection: background.fit) {
                Text("Filling the screen").tag("fill")
                Text("Whole, on a blurred copy").tag("fit")
            }
        } header: {
            Text("Photo backdrop")
        } footer: {
            Text(footer).font(.caption).foregroundStyle(.secondary)
        }
        .task(id: store.settings.panels.background.source) { loadAlbums() }
    }

    private var footer: String {
        switch store.settings.panels.background.source {
        case "photos": return "Shows a selection of up to 1,000 photos from the album, different each day. Videos are skipped."
        case "folder": return "Shows the pictures in the folder: JPEG, HEIC, PNG and most other formats."
        default: return "A new photo from Unsplash each day needs a free access key from unsplash.com/developers. Without one, the backdrop shows only photos already saved."
        }
    }

    @ViewBuilder private var photosOptions: some View {
        switch access {
        case .authorized, .limited:
            Picker("Album", selection: background.album) {
                if store.settings.panels.background.album == nil { Text("Choose an album").tag(String?.none) }
                ForEach(albums) { album in
                    Text("\(album.title) (\(album.count))").tag(String?.some(album.id))
                }
                if let missing = store.settings.panels.background.album, !albums.contains(where: { $0.id == missing }) {
                    // Until the album list has loaded, show the saved name rather than a blank menu.
                    let title = store.settings.panels.background.albumTitle ?? "Album"
                    Text(albums.isEmpty ? title : "\(title) (not found)").tag(String?.some(missing))
                }
            }
            .onChange(of: store.settings.panels.background.album) { _, id in
                if let album = albums.first(where: { $0.id == id }) { store.settings.panels.background.albumTitle = album.title }
            }
        case .notDetermined:
            LabeledContent("Photos") {
                Button("Allow Access…") {
                    Task {
                        access = await PhotoLibrary.requestAccess()
                        loadAlbums()
                    }
                }
            }
        default:
            LabeledContent("Photos") {
                Button("Open Privacy Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
                }
            }
            Text("Duffalo Kiosk isn't allowed to see your photos. Turn it on in System Settings › Privacy & Security › Photos.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var folderOptions: some View {
        LabeledContent("Folder") {
            HStack {
                Text(store.settings.panels.background.folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "None chosen")
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Button("Choose…", action: chooseFolder)
            }
        }
        Toggle("Include subfolders", isOn: background.subfolders)
    }

    private func loadAlbums() {
        access = PhotoLibrary.status
        guard store.settings.panels.background.source == "photos", PhotoLibrary.canRead else { return }
        Task.detached {
            let found = PhotoLibrary.albums()
            await MainActor.run { albums = found }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Show These Photos"
        if let current = store.settings.panels.background.folder { panel.directoryURL = URL(fileURLWithPath: current) }
        if panel.runModal() == .OK, let url = panel.url {
            store.settings.panels.background.folder = url.path
        }
    }
}
