import AppKit
import WebKit

/// Links that belong to another app on your Mac instead of a web page,
/// like `claude://`, `slack://`, `zoommtg://`, `vscode://` or `mailto:`.
///
/// This is how "Sign in with your browser" works for desktop apps: the app
/// opens a sign-in page in your browser, and when you finish, the page sends
/// you to an address like `claude://login?code=…`. The browser's job is to
/// pass that address to macOS, which hands it to the app.
///
/// Before this file, Vela silently dropped those addresses (WebKit can't
/// show them as a page), so the sign-in page loaded, you signed in, and
/// nothing ever reached the app.
///
/// Like Safari, Vela asks first ("Open Claude?") because any page could try
/// to launch apps. Tick "Always allow" and that website can open that app
/// without asking next time.
@MainActor
enum ExternalApps {
    /// Addresses WebKit shows itself. Anything else belongs to an app.
    private static let webSchemes: Set<String> = [
        "http", "https", "about", "data", "blob", "file", "javascript", "ws", "wss",
    ]

    /// Built-in Mac apps that every browser opens without asking.
    private static let trustedSchemes: Set<String> = ["mailto", "tel", "facetime", "facetime-audio", "sms"]

    private static let allowedKey = "vela.externalApps.allowed"

    /// Tabs that are already showing an "Open app?" question, so a page can't
    /// pile up dozens of them.
    private static var asking: Set<ObjectIdentifier> = []

    /// True for an address that should go to another app, not be loaded.
    static func isExternal(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        return !webSchemes.contains(scheme)
    }

    /// Hands `url` to the app that owns it, asking you first unless you've
    /// already said "Always allow" for this website and app.
    static func open(_ url: URL, from pageURL: URL?, in webView: WKWebView, isPrivate: Bool,
                     onNotice: (@MainActor (String) -> Void)?) {
        guard let scheme = url.scheme?.lowercased() else { return }
        // Never let a page reach Vela's own Spotify sign-in callback.
        guard scheme != "vela-spotify" else { return }
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            onNotice?("No app on this Mac opens “\(scheme):” links")
            return
        }
        // Vela itself (for example if a site links to http through a
        // wrapper scheme): nothing to hand off.
        if appURL.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL { return }

        let appName = FileManager.default.displayName(atPath: appURL.path)
            .replacingOccurrences(of: ".app", with: "")
        let site = pageURL.flatMap { $0.host() == nil ? nil : BrowserStore.siteName($0) } ?? ""
        let rememberKey = "\(site)|\(scheme)"

        if trustedSchemes.contains(scheme) || (!site.isEmpty && allowed.contains(rememberKey)) {
            launch(url, appName: appName, onNotice: onNotice)
            return
        }

        let id = ObjectIdentifier(webView)
        guard !asking.contains(id) else { return }
        asking.insert(id)

        let alert = NSAlert()
        alert.messageText = "Open “\(appName)”?"
        alert.informativeText = site.isEmpty
            ? "This page wants to open the \(appName) app."
            : "\(site) wants to open the \(appName) app. This is how signing in and links get passed from the browser to an app."
        alert.icon = NSWorkspace.shared.icon(forFile: appURL.path)
        alert.addButton(withTitle: "Open \(appName)")
        alert.addButton(withTitle: "Cancel")
        if !site.isEmpty && !isPrivate {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Always allow \(site) to open \(appName)"
        }

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            asking.remove(id)
            guard response == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on {
                var list = allowed
                list.insert(rememberKey)
                allowed = list
            }
            launch(url, appName: appName, onNotice: onNotice)
        }
        // A sheet on the tab's own window. A tab in the background has no
        // window, so use Vela's front window rather than a blocking box that
        // would freeze the whole app.
        if let window = webView.window ?? NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }

    private static func launch(_ url: URL, appName: String, onNotice: (@MainActor (String) -> Void)?) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(url, configuration: configuration) { _, error in
            Task { @MainActor in
                onNotice?(error == nil ? "Opened in \(appName)" : "Couldn't open \(appName)")
            }
        }
    }

    /// "website|scheme" pairs you said "Always allow" to.
    static var allowed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: allowedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: allowedKey) }
    }

    /// Forgets every "Always allow" (Settings ▸ Privacy).
    static func forgetAll() {
        UserDefaults.standard.removeObject(forKey: allowedKey)
    }
}
