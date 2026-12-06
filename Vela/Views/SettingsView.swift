import SwiftUI

/// One page of Vela ▸ Settings… (⌘,). Related pages share a sidebar entry
/// (a `SettingsGroup`) and sit side by side under a switcher at the top.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, shortcuts
    case appearance
    case privacy, security, sites
    case claude
    case spotify
    case focus, play
    case extensions

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .shortcuts: "Shortcuts"
        case .appearance: "Appearance"
        case .privacy: "Privacy"
        case .security: "Security"
        case .sites: "Sites"
        case .claude: "Claude"
        case .spotify: "Spotify"
        case .focus: "Focus"
        case .play: "Play"
        case .extensions: "Extensions"
        }
    }

    /// The sidebar entry this page lives under.
    var group: SettingsGroup {
        switch self {
        case .general, .shortcuts: .general
        case .appearance: .appearance
        case .privacy, .security, .sites: .privacy
        case .claude: .claude
        case .spotify: .spotify
        case .focus, .play: .focusPlay
        case .extensions: .extensions
        }
    }

    /// Where the Settings window remembers which page was open last.
    static let storageKey = "settingsPane"

    /// Set by the browser window, so code that isn't a view (like the ⌘K
    /// command list) can open Settings too.
    @MainActor static var opener: OpenSettingsAction?

    /// Opens Settings at this page.
    @MainActor func open() {
        UserDefaults.standard.set(rawValue, forKey: Self.storageKey)
        Self.opener?.callAsFunction()
    }
}

/// The entries in the Settings sidebar, top to bottom.
enum SettingsGroup: String, CaseIterable, Identifiable {
    case general, appearance, privacy, claude, spotify, focusPlay, extensions

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .privacy: "Privacy & Security"
        case .claude: "Claude"
        case .spotify: "Spotify"
        case .focusPlay: "Focus & Play"
        case .extensions: "Extensions"
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .privacy: "hand.raised"
        case .claude: "sparkle"
        case .spotify: "music.note"
        case .focusPlay: "leaf"
        case .extensions: "puzzlepiece.extension"
        }
    }

    /// The pages under this entry, in switcher order.
    var panes: [SettingsPane] { SettingsPane.allCases.filter { $0.group == self } }
}

extension OpenSettingsAction {
    /// `openSettings(.spotify)`: opens Settings straight at one page.
    @MainActor func callAsFunction(_ pane: SettingsPane) {
        UserDefaults.standard.set(pane.rawValue, forKey: SettingsPane.storageKey)
        callAsFunction()
    }
}

/// Vela ▸ Settings… (⌘,): a sidebar on the left, the chosen area on the
/// right, like System Settings.
///
/// This used to be eleven tabs across the top. They were wider than the
/// window, so macOS hid the last ones (Claude, Spotify, Shortcuts) behind a
/// small » button that was easy to miss. Now there are seven sidebar entries;
/// entries with more than one page (General, Privacy & Security, Focus & Play)
/// show a switcher at the top.
struct SettingsView: View {
    @AppStorage(SettingsPane.storageKey) private var pane: SettingsPane = .general

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsGroup.allCases, selection: Binding<SettingsGroup?>(
                get: { pane.group },
                set: { if let group = $0, group != pane.group { pane = group.panes[0] } }
            )) { group in
                Label(group.title, systemImage: group.icon)
                    .tag(group)
            }
            .listStyle(.sidebar)
            .frame(width: 190)

            Divider()

            VStack(spacing: 0) {
                let pages = pane.group.panes
                if pages.count > 1 {
                    Picker("Page", selection: $pane) {
                        ForEach(pages) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .padding(.top, 14)
                    .padding(.bottom, 2)
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(pane)
            }
        }
        .frame(width: 760, height: 600)
        .navigationTitle(pane.group.title)
    }

    @ViewBuilder private var detail: some View {
        switch pane {
        case .general: GeneralSettingsTab()
        case .shortcuts: ShortcutSettingsTab()
        case .appearance: AppearanceSettingsTab()
        case .privacy: PrivacySettingsTab()
        case .security: SecuritySettingsTab()
        case .sites: SiteSettingsList()
        case .claude: ClaudeSettingsTab()
        case .spotify: SpotifySettingsTab()
        case .focus: FocusSettingsTab()
        case .play: PlaySettingsTab()
        case .extensions: ExtensionSettingsTab()
        }
    }
}

/// Default browser, Safari bookmarks and reader mode.
struct GeneralSettingsTab: View {
    @Environment(BrowserStore.self) private var store
    @State private var importResult: String?

    var body: some View {
        let defaultBrowser = store.defaultBrowser
        let safari = store.safariBookmarks
        @Bindable var reader = ReaderSettings.shared

        Form {
            Section("Default browser") {
                if defaultBrowser.isDefault {
                    Label("Vela is your default browser", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(Nightglass.safe)
                } else {
                    HStack {
                        Text("Open links from other apps in Vela")
                        Spacer()
                        Button("Make Vela the Default Browser") {
                            Task { await defaultBrowser.makeDefault() }
                        }
                    }
                }
            }

            Section {
                switch safari.status {
                case .loaded:
                    LabeledContent("Status", value: "\(safari.allBookmarks.count) bookmarks in \(safari.folders.count) folders")
                    HStack {
                        Button("Copy All into Vela Bookmarks") {
                            let added = store.importSafariBookmarks()
                            importResult = added == 0 ? "Everything was already in Vela." : "Copied \(added) bookmarks."
                        }
                        if let importResult {
                            Text(importResult).foregroundStyle(Nightglass.mutedText)
                        }
                    }
                case .needsAccess:
                    Text("Vela needs Full Disk Access to read Safari's bookmarks. Turn on Vela in System Settings ▸ Privacy & Security ▸ Full Disk Access (use + to add it).")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Open Full Disk Access Settings") { safari.openFullDiskAccessSettings() }
                        Button("Check Again") { safari.reload(force: true) }
                    }
                case .notFound:
                    Text("No Safari bookmarks were found on this Mac.")
                }
            } header: {
                Text("Safari bookmarks")
            } footer: {
                Text("Vela reads Safari's bookmarks live (sidebar ▸ Safari) and never changes them. Bookmarks synced to Safari through iCloud show up too.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Nightglass.mutedText)
            }

            TabsSettingsSection()

            HandoffSetting()
            ContainersSettingsSection()

            UpdatesSection()

            Section("Reader") {
                Picker("Text size", selection: $reader.fontSize) {
                    ForEach([15.0, 17, 19, 21, 24], id: \.self) { size in
                        Text("\(Int(size)) pt").tag(size)
                    }
                }
                Picker("Font", selection: $reader.font) {
                    ForEach(ReaderFont.allCases) { font in
                        Text(font.name).tag(font)
                    }
                }
                Picker("Page", selection: $reader.page) {
                    ForEach(ReaderPage.allCases) { page in
                        Text(page.name).tag(page)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .tint(Nightglass.accent)
        .onAppear {
            defaultBrowser.refresh()
            safari.reload()
        }
    }
}

/// Themes and the parts of the window you can show or hide.
struct AppearanceSettingsTab: View {
    var body: some View {
        @Bindable var appearance = Appearance.shared

        Form {
            Section("Theme") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                    // Themes past the first six unlock as you level up in Play.
                    ForEach(Theme.all.filter { $0.unlockLevel <= Play.shared.level }) { theme in
                        ThemeSwatch(theme: theme, isSelected: appearance.settings.themeID == theme.id) {
                            withAnimation(.easeInOut(duration: 0.3)) {
                                appearance.settings.themeID = theme.id
                                appearance.settings.customAccent = nil
                                appearance.settings.customGlowTop = nil
                                appearance.settings.customGlowBottom = nil
                            }
                        }
                    }
                }
                .padding(.vertical, 4)

                if let next = Theme.all.filter({ $0.unlockLevel > Play.shared.level }).min(by: { $0.unlockLevel < $1.unlockLevel }) {
                    Text("Reach level \(next.unlockLevel) in Play to unlock the \(next.name) theme.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                ColorPicker("Accent color", selection: Binding(
                    get: { appearance.accent },
                    set: { appearance.settings.customAccent = $0.hexValue }
                ), supportsOpacity: false)

                if appearance.settings.customAccent != nil {
                    Button("Use the theme's accent color") { appearance.settings.customAccent = nil }
                }

                LabeledContent("Background glow") {
                    Slider(value: $appearance.settings.glowIntensity, in: 0...1)
                        .frame(width: 200)
                }
                Toggle("Animations", isOn: $appearance.settings.animationsEnabled)
            }

            LeanModeSettingsSection()

            CustomBackgroundSection()

            Section("Window") {
                Toggle("Show bookmarks bar", isOn: $appearance.settings.showBookmarksBar)
                Toggle("Compact tabs", isOn: $appearance.settings.compactTabs)
                TabPreviewToggle()
                Toggle("Show bookmarks button in toolbar", isOn: $appearance.settings.showBookmarksButton)
                Toggle("Show share button in toolbar", isOn: $appearance.settings.showShareButton)
            }

            Section("New Tab page") {
                Toggle("Show greeting", isOn: $appearance.settings.showGreeting)
                Toggle("Show shortcuts", isOn: $appearance.settings.showShortcuts)
                Toggle("Show blocked trackers count", isOn: $appearance.settings.showBlockedStats)
            }

            NewTabBackgroundSettingsSection()

            DarkModeSettingsSection()

            SiteBoostsSettingsSection()

            Section {
                Button("Reset Appearance to Defaults") { appearance.reset() }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .tint(Nightglass.accent)
    }
}

/// A clickable preview of a theme: its background, glows and accent.
private struct ThemeSwatch: View {
    let theme: Theme
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    Color(hex: theme.background)
                    RadialGradient(colors: [Color(hex: theme.glowTop), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: 90)
                    RadialGradient(colors: [Color(hex: theme.glowBottom), .clear],
                                   center: .bottomTrailing, startRadius: 0, endRadius: 90)
                    HStack(spacing: 4) {
                        Capsule().fill(Color(hex: theme.accent)).frame(width: 28, height: 6)
                        Circle().fill(Color(hex: theme.warm)).frame(width: 6, height: 6)
                        Circle().fill(Color(hex: theme.cool)).frame(width: 6, height: 6)
                    }
                    .padding(8)
                }
                .frame(height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isSelected ? Color(hex: theme.accent) : Color.white.opacity(0.12),
                                      lineWidth: isSelected ? 2 : 1)
                )
                Text(theme.name)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(theme.name) theme")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Settings ▸ General ▸ Updates. See Updater.swift for how updates work.
struct UpdatesSection: View {
    var body: some View {
        @Bindable var updater = Updater.shared

        Section("Updates") {
            LabeledContent("Version", value: updater.versionDescription)
            if updater.isAvailable {
                Toggle("Check for updates automatically", isOn: $updater.checksAutomatically)
                Toggle(isOn: $updater.installsAutomatically) {
                    Text("Install updates automatically")
                    Text("Updates, including security fixes, install when you quit Vela.")
                }
                .disabled(!updater.checksAutomatically)
                Toggle(isOn: $updater.getsBetaUpdates) {
                    Text("Get beta updates")
                    Text("Try new features as soon as they're merged. Beta builds are a little less tested.")
                }
                HStack {
                    Button("Check Now") { updater.checkNow() }
                    if let last = updater.lastCheck {
                        Text("Last checked \(last.formatted(.relative(presentation: .named)))")
                            .foregroundStyle(Nightglass.mutedText)
                    }
                }
            }
            if let pending = updater.pendingMacOSUpdate {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.shield.fill").foregroundStyle(Nightglass.caution)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("macOS update available")
                        Text("\(pending). Vela uses Safari's web engine, which only gets security fixes through macOS updates.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Nightglass.mutedText)
                    }
                    Spacer()
                    Button("Open Software Update") { updater.openSoftwareUpdate() }
                }
            }
            if !updater.isAvailable, let reason = updater.unavailableReason {
                Text(reason)
                    .foregroundStyle(Nightglass.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                if updater.installedCopy != nil {
                    Button("Open Installed Vela") { updater.switchToInstalledCopy() }
                }
            }
        }
    }
}

/// Settings ▸ Appearance ▸ Window: page pictures when hovering over a tab.
private struct TabPreviewToggle: View {
    @AppStorage("vela.tabPreviews") private var showsPreviews = true

    var body: some View {
        Toggle("Show a preview when hovering over a tab", isOn: $showsPreviews)
    }
}

/// Settings ▸ Appearance ▸ Lean mode: one choice for when Vela drops its
/// costly looks, plus switches to keep the parts you like. Replaces the
/// Battery saver switch. The rules live in App/Energy.swift.
struct LeanModeSettingsSection: View {
    private var appearance: Appearance { .shared }

    var body: some View {
        @Bindable var appearance = appearance
        Section {
            Picker(selection: Binding(
                get: { appearance.settings.lean },
                set: { appearance.settings.leanMode = $0 }
            )) {
                ForEach(LeanMode.allCases, id: \.self) { Text($0.title).tag($0) }
            } label: {
                Text("Lean mode")
                Text("A lighter Vela that uses less battery and memory. A leaf in the toolbar shows when it's on. It also turns on by itself when your battery is at 30% or less, or macOS Low Power Mode is on.")
            }
            .pickerStyle(.segmented)

            LabeledContent("While it's on") {
                VStack(alignment: .leading, spacing: 3) {
                    Text("• Animations, glows and moving backgrounds stop")
                    Text("• Hovering a tab shows no page picture")
                    Text("• Tabs you leave alone sleep after 5 minutes")
                }
                .font(.system(size: 12))
                .foregroundStyle(Nightglass.secondaryText)
            }

            Toggle(isOn: keep(\.leanKeepsGlass)) {
                Text("Keep frosted glass")
                Text("The blur behind the toolbar and panels. It costs the most: macOS redraws what's behind the window whenever it changes.")
            }
            Toggle(isOn: keep(\.leanKeepsNewTabPhoto)) {
                Text("Keep New Tab photo")
                Text("Each photo is downloaded and held in memory.")
            }
            Toggle(isOn: keep(\.leanKeepsPip)) {
                Text("Keep Pip")
                Text("Pip stays in the toolbar, holding still.")
            }
        } header: {
            Text("Lean mode")
        }
        .toggleStyle(.switch)
        .tint(Nightglass.accent)
    }

    private func keep(_ keyPath: WritableKeyPath<AppearanceSettings, Bool?>) -> Binding<Bool> {
        Binding(
            get: { appearance.settings[keyPath: keyPath] ?? false },
            set: { appearance.settings[keyPath: keyPath] = $0 }
        )
    }
}

/// The leaf in the toolbar while Lean mode is on. Click it for the setting.
struct LeanModeIndicator: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if Energy.shared.isLean {
            Button { openSettings(.appearance) } label: {
                Image(systemName: "leaf.fill")
                    .foregroundStyle(Color(hex: 0x5BD68A))
            }
            .buttonStyle(IconButtonStyle())
            .help(Energy.shared.lowPowerMode
                  ? "Lean mode is on because macOS Low Power Mode is on. Click for Lean mode settings."
                  : Energy.shared.batteryIsLow
                  ? "Lean mode is on because your battery is low. Click for Lean mode settings."
                  : "Lean mode is on: Vela is saving battery. Click for Lean mode settings.")
            .transition(.scale.combined(with: .opacity))
        }
    }
}
