import SwiftUI
import ServiceManagement
import Photos

struct SettingsView: View {
    @Bindable var store: SettingsStore

    var body: some View {
        TabView {
            GeneralTab(store: store).tabItem { Label("General", systemImage: "display") }
            PanelsTab(store: store).tabItem { Label("Panels", systemImage: "square.grid.2x2") }
            ButtonsTab(store: store).tabItem { Label("Buttons", systemImage: "circle.grid.2x1") }
        }
        .frame(width: 520)
        .padding(.vertical, 8)
    }
}

struct GeneralTab: View {
    @Bindable var store: SettingsStore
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
    @State private var location = ""

    var body: some View {
        Form {
            Section("Show") {
                Toggle("Date", isOn: $store.settings.panels.calendar.enabled)
                Toggle("Clock", isOn: $store.settings.panels.clock.enabled)
                Toggle("Weather", isOn: $store.settings.panels.weather.enabled)
                Toggle("Quotations", isOn: $store.settings.panels.quotes.enabled)
                Toggle("This day in history", isOn: $store.settings.panels.history.enabled)
                Toggle("Photo backdrop", isOn: $store.settings.panels.background.enabled)
            }
            Section("Clock") {
                Toggle("24-hour time", isOn: Binding(get: { !store.settings.panels.clock.hour12 },
                                                     set: { store.settings.panels.clock.hour12 = !$0 }))
            }
            Section {
                TextField("Location", text: $location, prompt: Text("latitude, longitude"))
                    .onSubmit(saveLocation)
                Picker("Units", selection: $store.settings.panels.weather.units) {
                    Text("°F, mph").tag("imperial")
                    Text("°C, km/h").tag("metric")
                }
            } header: {
                Text("Weather")
            } footer: {
                Text("From the US National Weather Service, so US locations only for now. Find your coordinates by right-clicking a spot in Apple Maps.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            BackdropSection(store: store)
        }
        .formStyle(.grouped)
        .onAppear { location = store.settings.panels.weather.location ?? "" }
        .onDisappear(perform: saveLocation)
    }

    private func saveLocation() {
        let trimmed = location.trimmingCharacters(in: .whitespaces)
        store.settings.panels.weather.location = trimmed.isEmpty ? nil : trimmed
    }
}

struct ButtonsTab: View {
    @Bindable var store: SettingsStore

    var body: some View {
        Form {
            Section {
                Toggle("Headlines button (☰)", isOn: $store.settings.controls.news)
            }
            Section {
                ForEach($store.settings.controls.links) { $link in
                    HStack {
                        TextField("Icon", text: $link.icon).frame(width: 44)
                        TextField("Name", text: $link.label).frame(width: 120)
                        TextField("Address", text: $link.url, prompt: Text("http://…"))
                        Button(role: .destructive) {
                            store.settings.controls.links.removeAll { $0.id == link.id }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                    .labelsHidden()
                }
                Button("Add a button") { store.settings.controls.links.append(.init()) }
            } header: {
                Text("More buttons")
            } footer: {
                Text("Each opens a page over the display, such as a smart-home dashboard.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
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
