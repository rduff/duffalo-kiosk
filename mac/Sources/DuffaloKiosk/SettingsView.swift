import SwiftUI
import ServiceManagement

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
            Section {
                SecureField("Unsplash access key", text: $store.settings.panels.background.unsplashKey)
            } header: {
                Text("Photo backdrop")
            } footer: {
                Text("A new photo from Unsplash each day needs a free access key from unsplash.com/developers. Without one, the backdrop shows only photos already saved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
