import AppKit
import SwiftUI

extension BrowserStore {
    /// Connects a toggle or picker straight to one privacy setting.
    /// Example: `Toggle("Block pop-ups", isOn: store.privacyBinding(\.blockPopups))`
    func privacyBinding<Value>(_ keyPath: WritableKeyPath<PrivacySettings, Value>) -> Binding<Value> {
        Binding(
            get: { self.privacy[keyPath: keyPath] },
            set: { newValue in self.updatePrivacy { $0[keyPath: keyPath] = newValue } }
        )
    }
}

/// The shield button in the toolbar, with a badge counting trackers blocked on this page.
struct ShieldButton: View {
    @Environment(BrowserStore.self) private var store
    let tab: BrowserTab
    @State private var isOpen = false

    var body: some View {
        let isUp = store.shieldsUp(for: tab)
        let count = tab.trackersFound.count + tab.adsBlocked

        Button { isOpen.toggle() } label: {
            // On: a filled shield with a check, in the theme color (the same
            // picture as the panel's "Shield is on"). Off: a crossed-out shield.
            // (The old "on" picture was a half-filled shield, which read as off.)
            Image(systemName: isUp ? "checkmark.shield.fill" : "shield.slash")
                .foregroundStyle(isUp ? Nightglass.accent : Nightglass.caution)
                .contentTransition(.symbolEffect(.replace))
                .overlay(alignment: .topTrailing) {
                    if isUp && count > 0 {
                        Text("\(count)")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color(hex: 0x0B0B12))
                            .padding(.horizontal, 3.5)
                            .frame(minWidth: 14, minHeight: 13)
                            .background(Capsule().fill(Nightglass.accent))
                            .offset(x: 9, y: -7)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(Nightglass.spring, value: count)
        }
        .buttonStyle(IconButtonStyle())
        .help(isUp ? "Shield is on: \(count) ads and trackers blocked on this page"
              : (store.privacy.blockingLevel == .off ? "Shield is off everywhere (Blocking level: Off)" : "Shield is off for this site"))
        .accessibilityLabel(isUp ? "Privacy shield, \(count) ads and trackers blocked" : "Privacy shield off")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            ShieldPopover(tab: tab)
                .environment(store)
                .preferredColorScheme(.dark)
        }
    }
}

/// The panel that drops down from the shield button.
struct ShieldPopover: View {
    @Environment(BrowserStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let tab: BrowserTab
    @State private var showTrackers = false
    /// How tall the scrolling part wants to be (measured), so the panel is
    /// only as tall as it needs and scrolls only when it must.
    @State private var contentHeight: CGFloat = 420

    var body: some View {
        let site = tab.url.map(BrowserStore.siteName) ?? "New Tab"
        let isUp = store.shieldsUp(for: tab)

        VStack(alignment: .leading, spacing: 0) {
            // The top line stays put; everything below it scrolls when the
            // panel is taller than the screen has room for.
            HStack(spacing: 12) {
                Image(systemName: isUp ? "checkmark.shield.fill" : "shield.slash")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isUp ? Nightglass.accent : Nightglass.mutedText)
                    .frame(width: 40, height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Nightglass.accent.opacity(isUp ? 0.22 : 0.08))
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isUp ? "Shield is on" : "Shield is off")
                        .font(.system(size: 15, weight: .semibold))
                    Text(site)
                        .font(.system(size: 12))
                        .foregroundStyle(Nightglass.mutedText)
                        .lineLimit(1)
                }
                Spacer()
                Toggle("Shield for \(site)", isOn: Binding(
                    get: { isUp },
                    set: { _ in store.toggleShields(for: tab) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(Nightglass.accent)
                .disabled(tab.url == nil)
            }
            .padding(18)

            Divider()

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                        GridRow {
                            StatTile(value: tab.adsBlocked, label: "Ads blocked", color: Nightglass.accent)
                            StatTile(value: tab.trackersFound.count, label: "Trackers", color: Nightglass.accent)
                        }
                        GridRow {
                            StatTile(value: tab.popupsBlocked.count, label: "Pop-ups", color: Nightglass.claude)
                            StatTile(value: store.trackersBlockedTotal + store.adsBlockedTotal, label: "All time", color: Nightglass.spotify)
                        }
                    }

                    if !tab.trackersFound.isEmpty {
                        DisclosureGroup("Blocked on this page", isExpanded: $showTrackers) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(tab.trackersFound, id: \.self) { domain in
                                    Text(domain)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(Nightglass.secondaryText)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                        }
                        .font(.system(size: 12.5, weight: .medium))
                    }

                    if tab.url != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("JavaScript on \(site)")
                                .font(.system(size: 12.5, weight: .medium))
                            ScriptSlider(level: Binding(
                                get: { store.scriptLevel(for: tab) },
                                set: { store.setScriptLevel($0, for: tab) }
                            ))
                        }
                    }

                    if tab.url != nil, isUp, store.privacy.filterListsEnabled {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: Binding(
                                get: { store.blocksAds(for: tab) },
                                set: { _ in store.toggleAdBlocking(for: tab) }
                            )) {
                                Label("Block ads on \(site)", systemImage: "rectangle.badge.xmark")
                                    .font(.system(size: 12.5, weight: .medium))
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .tint(Nightglass.accent)
                            Text("Turn off for sites you want to support, or if a page looks broken. Trackers stay blocked.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Nightglass.mutedText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if tab.url != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: Binding(
                                get: { store.allowsSignIn(for: tab) },
                                set: { _ in store.toggleSignIn(for: tab) }
                            )) {
                                Text("Allow sign-in on \(site)")
                                    .font(.system(size: 12.5, weight: .medium))
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .tint(Nightglass.accent)
                            Text("Trouble logging in? This lets sign-in cookies through while ads and trackers stay blocked.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Nightglass.mutedText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: Binding(
                                get: { store.isLockedDown(tab) },
                                set: { _ in store.toggleLockdown(for: tab) }
                            )) {
                                Label("Lockdown Mode on \(site)", systemImage: "lock.shield")
                                    .font(.system(size: 12.5, weight: .medium))
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .tint(Nightglass.accent)
                            Text("Apple's strictest protection, for sites you don't trust or ones that matter a lot, like your bank. Some fancy features (3D, fast scripts, some fonts) turn off.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Nightglass.mutedText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if store.privacy.blockPopups {
                            Toggle(isOn: Binding(
                                get: { store.allowsPopups(for: tab) },
                                set: { store.setPopupsAllowed($0, for: site) }
                            )) {
                                Text("Allow pop-ups on \(site)")
                                    .font(.system(size: 12.5, weight: .medium))
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .tint(Nightglass.accent)
                        }
                    }

                    Divider()

                    PrivacyControls()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: min(contentHeight, Self.maxScrollHeight))
            .scrollIndicators(.automatic)

            Divider()

            HStack(spacing: 16) {
                Button {
                    dismiss()
                    store.isCookieManagerVisible = true
                } label: {
                    Label("Cookies…", systemImage: "list.bullet.rectangle")
                }
                Button {
                    dismiss()
                    store.isSiteSettingsVisible = true
                } label: {
                    Label("Site Settings…", systemImage: "globe")
                }
            }
            .font(.system(size: 12.5, weight: .medium))
            .buttonStyle(.plain)
            .foregroundStyle(Nightglass.accent)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .frame(width: 350)
    }

    /// The most the middle part may grow before it scrolls: the screen's
    /// usable height, minus room for the toolbar, the panel's top line and
    /// its buttons. (A popover taller than the screen gets cut off.)
    private static var maxScrollHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return max(240, screen - 260)
    }
}

/// The privacy switches. Used in the shield panel and in Settings (⌘,).
struct PrivacyControls: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            SettingRow("Block trackers and ads") {
                Picker("Blocking level", selection: store.privacyBinding(\.blockingLevel)) {
                    ForEach(BlockingLevel.allCases) { level in
                        Text(level.title).tag(level)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
            }
            SettingRow("Block pop-ups") {
                Toggle("Block pop-ups", isOn: store.privacyBinding(\.blockPopups))
            }
            SettingRow("Block third-party cookies") {
                Toggle("Block third-party cookies", isOn: store.privacyBinding(\.blockThirdPartyCookies))
            }
            SettingRow("Upgrade connections to HTTPS") {
                Toggle("Upgrade connections to HTTPS", isOn: store.privacyBinding(\.upgradeToHTTPS))
            }
            SettingRow("Warn before insecure sites") {
                Toggle("Warn before insecure sites", isOn: store.privacyBinding(\.httpsOnly))
            }
            SettingRow("Block websites from my home network") {
                Toggle("Block websites from my home network", isOn: store.privacyBinding(\.blockLocalNetworkAccess))
            }
            SettingRow("Fingerprinting protection") {
                Toggle("Fingerprinting protection", isOn: store.privacyBinding(\.fingerprintProtection))
            }
            SettingRow("DuckDuckGo suggestions as I type") {
                Toggle("DuckDuckGo suggestions as I type", isOn: store.privacyBinding(\.searchSuggestions))
            }
            SettingRow("Remove tracking from links") {
                Toggle("Remove tracking from links", isOn: store.privacyBinding(\.stripTrackingParameters))
            }
            SettingRow("Ask sites not to sell my data (GPC)") {
                Toggle("Ask sites not to sell my data (GPC)", isOn: store.privacyBinding(\.globalPrivacyControl))
            }
            SettingRow("Reject cookie pop-ups for me") {
                Toggle("Reject cookie pop-ups for me", isOn: store.privacyBinding(\.dismissCookieBanners))
            }
        }
        .toggleStyle(.switch)
        .tint(Nightglass.accent)
    }
}

/// A label on the left and a control on the right.
struct SettingRow<Control: View>: View {
    let title: String
    let control: Control

    init(_ title: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.control = control()
    }

    var body: some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer()
            control.labelsHidden()
        }
        .padding(.vertical, 7)
    }
}

/// A big number with a small label, like "31 Trackers".
struct StatTile: View {
    let value: Int
    let label: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .contentTransition(.numericText())
                .animation(Nightglass.spring, value: value)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Nightglass.mutedText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
    }
}

/// "Pop-up blocked from example.com · Allow once" at the bottom of the window.
struct PopupBlockedToast: View {
    @Environment(BrowserStore.self) private var store
    let popup: BlockedPopup

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "rectangle.on.rectangle.slash")
                .foregroundStyle(Nightglass.claude)
                .accessibilityHidden(true)
            Text(message)
                .font(.system(size: 13))
            if popup.url != nil {
                Button("Allow once") { store.allowBlockedPopup() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.18)))
            }
            // Pop-under ads are never worth allowing for a whole site.
            if !popup.isPopUnder, let site = popup.site {
                Button("Always allow") { store.alwaysAllowBlockedPopups() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Nightglass.accent)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .help("Let \(site) open new tabs and pop-ups. Undo in Site Settings.")
            }
            Button { store.blockedPopup = nil } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(IconButtonStyle(size: 22))
            .help("Dismiss")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassPanel(cornerRadius: 14)
        .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
    }

    private var message: String {
        if popup.isPopUnder {
            guard let url = popup.url else { return "Pop-under ad blocked" }
            return "Pop-under ad blocked from \(BrowserStore.siteName(url))"
        }
        guard let site = popup.site else { return "New tab blocked" }
        return "\(site) tried to open a new tab"
    }
}

/// The script-blocking slider: Allow all · Block 3rd-party · Block all.
struct ScriptSlider: View {
    @Binding var level: ScriptLevel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Slider(
                value: Binding(
                    get: { Double(level.rawValue) },
                    set: { level = ScriptLevel(rawValue: Int($0.rounded())) ?? .allowAll }
                ),
                in: 0...2,
                step: 1
            )
            .tint(color)
            .accessibilityValue(level.title)

            HStack {
                ForEach(ScriptLevel.allCases) { option in
                    Text(option.shortTitle)
                        .font(.system(size: 11, weight: option == level ? .semibold : .regular))
                        .foregroundStyle(option == level ? color : Nightglass.mutedText)
                    if option != ScriptLevel.allCases.last {
                        Spacer()
                    }
                }
            }
            Text(level.detail)
                .font(.system(size: 11.5))
                .foregroundStyle(Nightglass.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var color: Color {
        switch level {
        case .allowAll: Nightglass.accent
        case .blockThirdParty: Nightglass.caution
        case .blockAll: Nightglass.danger
        }
    }
}

/// Settings ▸ Privacy ▸ Ad blocker: the filter lists, when they last
/// updated, and the optional annoyances list.
struct FilterListSettings: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        let lists = store.filterLists
        Toggle(isOn: store.privacyBinding(\.filterListsEnabled)) {
            Text("Block ads with EasyList and EasyPrivacy")
            Text("The community lists uBlock Origin and Adblock Plus use, about 140,000 rules. Blocking happens inside WebKit, before anything downloads.")
        }
        Toggle(isOn: store.privacyBinding(\.annoyanceListEnabled)) {
            Text("Also hide annoyances")
            Text("Cookie notices, chat bubbles and newsletter pop-ups (Fanboy's Annoyances list). Can hide things some sites need.")
        }
        .disabled(!store.privacy.filterListsEnabled)
        if store.privacy.filterListsEnabled {
            LabeledContent("Status") {
                switch lists.state {
                case .off: Text("Off")
                case .building:
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Preparing lists…")
                    }
                case .ready: Text("\(lists.ruleCount.formatted()) rules in use")
                case .failed(let message): Text(message).foregroundStyle(Nightglass.caution)
                }
            }
            ForEach(FilterLists.sources(for: store.privacy)) { source in
                LabeledContent(source.title) {
                    Text(lists.versions[source.id].map { "\(source.detail) · \($0)" } ?? source.detail)
                        .foregroundStyle(Nightglass.mutedText)
                }
            }
            LabeledContent("Updated") {
                HStack(spacing: 8) {
                    Text(lists.lastDownloaded.map { $0.formatted(.relative(presentation: .named)) } ?? "Using the lists that came with Vela")
                        .foregroundStyle(Nightglass.mutedText)
                    Button(lists.isDownloading ? "Updating…" : "Update Now") { store.updateFilterListsNow() }
                        .disabled(lists.isDownloading)
                }
            }
            if let message = lists.downloadMessage {
                Text(message).font(.system(size: 11.5)).foregroundStyle(Nightglass.caution)
            }
            Text("Lists update by themselves every 4 days. Turn the ad blocker off for one site in the shield panel. Lists by the EasyList authors (easylist.to).")
                .font(.system(size: 11.5))
                .foregroundStyle(Nightglass.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Extra ad switches, shown in Settings ▸ Privacy.
struct AdControls: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        Toggle(isOn: store.privacyBinding(\.popUnderProtection)) {
            Text("Pop-under protection")
            Text("Stops ad tabs that open when you click anywhere on a page")
        }
        Toggle(isOn: store.privacyBinding(\.blockInterstitialAds)) {
            Text("Block interstitial ads")
            Text("Removes full-screen ads that cover a page before you can read it")
        }
        Toggle(isOn: store.privacyBinding(\.blockEmbeddedAds)) {
            Text("Block embedded ads")
            Text("Blocks video ads and ad boxes inside articles")
        }
    }
}

/// "This site asked for a passkey" at the bottom of the window. Vela can't
/// use passkeys (see Passkeys.swift), so this points to the password sign-in
/// or, for passkey-only sites, Safari.
struct PasskeyToast: View {
    let tab: BrowserTab

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.badge.key")
                .foregroundStyle(Nightglass.claude)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("This site asked for a passkey")
                    .font(.system(size: 13, weight: .semibold))
                Text("Apple only lets approved browsers use passkeys. Choose “password” or “try another way” on the page, or open it in Safari.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Nightglass.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 380, alignment: .leading)
            if let url = tab.url {
                Button("Open in Safari") {
                    Passkeys.openInSafari(url)
                    tab.passkeyAsked = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Nightglass.accent)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.18)))
            }
            Button { tab.passkeyAsked = false } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(IconButtonStyle(size: 22))
            .help("Dismiss")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassPanel(cornerRadius: 14)
        .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
    }
}
