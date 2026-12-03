import AppKit
import SwiftUI
import WebKit

/// Quick windows: a link you click in another app (Mail, Slack, Messages…)
/// opens in a small window of its own instead of a new tab, so a quick look
/// doesn't clutter your tabs. Click **Open in Vela** (⌘O) to keep it as a
/// tab, or just close it. Turn it off in Settings ▸ General ▸ Tabs.
@MainActor
final class QuickWindows: NSObject, NSWindowDelegate {
    static let shared = QuickWindows()

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "vela.quickWindows") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "vela.quickWindows") }
    }

    /// Each open quick window and the tab inside it.
    private var open: [ObjectIdentifier: (window: NSWindow, tab: BrowserTab)] = [:]

    func open(_ url: URL, store: BrowserStore) {
        let tab = BrowserTab(configuration: store.configuration(forContainer: nil), isPrivate: false,
                             ruleList: store.ruleList, privacy: store.privacy)
        store.connect(tab)
        // Closing the page (window.close()) closes the quick window.
        tab.onCloseRequested = { [weak self, weak tab] in
            if let tab { self?.close(tab) }
        }
        tab.load(url)

        let size = NSSize(width: 980, height: 700)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 360)
        window.backgroundColor = NSColor(Nightglass.background)
        window.delegate = self
        window.contentView = NSHostingView(rootView:
            QuickWindowView(tab: tab,
                            keep: { [weak self, weak store, weak tab] in
                                guard let self, let store, let tab else { return }
                                self.keep(tab, in: store)
                            },
                            close: { [weak self, weak tab] in if let tab { self?.close(tab) } })
                .environment(store)
                .preferredColorScheme(.dark)
        )
        // Cascade from the last quick window, or center on the screen.
        if let last = open.values.map(\.window).last {
            window.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 28, y: last.frame.maxY - 28))
        } else {
            window.center()
        }
        open[ObjectIdentifier(window)] = (window, tab)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Open in Vela: moves the page into the main window as a normal tab.
    func keep(_ tab: BrowserTab, in store: BrowserStore) {
        guard let entry = open.first(where: { $0.value.tab === tab }) else { return }
        open[entry.key] = nil
        let window = entry.value.window
        window.delegate = nil
        window.contentView = nil // lets go of the web view so the tab can show it
        window.close()
        tab.onCloseRequested = { [weak store, weak tab] in
            if let tab { store?.close(tab) }
        }
        store.adoptQuickTab(tab)
        if let main = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
            main.makeKeyAndOrderFront(nil)
        }
        NSApp.activate()
    }

    func close(_ tab: BrowserTab) {
        guard let entry = open.first(where: { $0.value.tab === tab }) else { return }
        entry.value.window.close() // windowWillClose cleans up
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let entry = open.removeValue(forKey: ObjectIdentifier(window)) else { return }
        entry.tab.webView.stopLoading()
        entry.tab.webView.loadHTMLString("", baseURL: nil) // stops sound and video
        window.contentView = nil
    }
}

extension BrowserStore {
    /// Adds a tab from a quick window to the end of the tab strip and shows it.
    func adoptQuickTab(_ tab: BrowserTab) {
        tabs.append(tab)
        selectedTabID = tab.id
    }
}

/// What's inside a quick window: a slim bar and the page.
struct QuickWindowView: View {
    @Environment(BrowserStore.self) private var store
    let tab: BrowserTab
    let keep: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                // Room for the window's close/minimize/zoom buttons.
                Spacer().frame(width: 64)
                Button { tab.webView.goBack() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(IconButtonStyle(size: 26))
                    .disabled(!tab.canGoBack)
                Button { tab.webView.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(IconButtonStyle(size: 26))
                VStack(alignment: .leading, spacing: 1) {
                    Text(tab.title.isEmpty ? "Loading…" : tab.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Nightglass.text)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        if tab.url?.scheme == "https" {
                            Image(systemName: "lock.fill").font(.system(size: 9))
                        }
                        Text(tab.url.map(BrowserStore.siteName) ?? "")
                            .lineLimit(1)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Nightglass.mutedText)
                }
                Spacer()
                Button {
                    if let url = tab.url {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }
                } label: { Image(systemName: "link") }
                    .buttonStyle(IconButtonStyle(size: 26))
                    .help("Copy Link")
                Button(action: keep) {
                    Label("Open in Vela", systemImage: "arrow.up.forward.app")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Nightglass.accent.opacity(0.85)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("o", modifiers: .command)
                .help("Keep this page as a tab in the main window (⌘O)")
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(NightglassBackdrop())

            if tab.isLoading {
                ProgressView(value: tab.progress)
                    .progressViewStyle(.linear)
                    .tint(Nightglass.claude)
                    .frame(height: 2)
            }
            WebViewContainer(webView: tab.webView)
                .overlay(alignment: .topTrailing) {
                    // "Save password?" for a login typed in this window.
                    if let prompt = store.passwordPrompt, prompt.tabID == tab.id {
                        PasswordSaveBanner(prompt: prompt)
                            .padding(14)
                    }
                }
        }
        .background(Button("", action: close).keyboardShortcut("w", modifiers: .command).opacity(0))
    }
}

/// Settings ▸ General ▸ Tabs.
struct QuickWindowSetting: View {
    @State private var isOn = QuickWindows.isEnabled

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { isOn = $0; QuickWindows.isEnabled = $0 })) {
            Text("Open links from other apps in a quick window")
            Text("A small window for a quick look. Click Open in Vela to keep it as a tab.")
        }
    }
}
