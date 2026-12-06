import AppKit
import Foundation
import Observation
import WebKit

/// One browser tab.
///
/// Each tab owns its own `WKWebView` (Apple's WebKit engine, the same one
/// Safari uses), so switching tabs keeps each page exactly where you left it.
///
/// `@Observable` means SwiftUI watches these properties: when `title` or
/// `isLoading` changes, any view that reads them redraws automatically.
@MainActor
@Observable
final class BrowserTab: Identifiable {
    let id = UUID()
    let webView: WKWebView
    /// Private tabs keep no history, and each one opened from scratch has its
    /// own in-memory cookies and cache, gone when the tab (and any tabs
    /// opened from it) close.
    let isPrivate: Bool

    var title = "New Tab"
    var url: URL?
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var progress: Double = 0
    /// Which tab group this tab belongs to, if any.
    var groupID: UUID?
    /// Pinned tabs stay small at the left of the tab strip.
    var isPinned = false
    /// The container (separate cookie jar) this tab lives in, if any.
    var containerID: UUID?
    /// Tracker companies the shield caught on the current page.
    var trackersFound: [String] = []
    /// Pop-ups the shield stopped on the current page.
    var popupsBlocked: [URL] = []
    /// Requests the ad blocker's filter lists stopped on the current page.
    var adsBlocked = 0
    /// The link under the mouse pointer, shown with its safety check at the bottom of the page.
    var hoveredLink: URL?
    /// Set when the link checker stopped a dangerous page from opening.
    var linkWarning: LinkWarning?
    /// Saved logins for this page's website (they make the key button appear).
    var savedLogins: [PasswordEntry] = []
    /// Set when a site has no secure (https) version: the "Not Secure" warning.
    var httpsWarning: URL?
    /// Set when focus mode stopped this page from opening (the "Stay focused" screen).
    var focusBlocked: URL?
    /// Set when a page couldn't load (no connection, a security problem, the
    /// site didn't answer). Shows "This page didn't load · Try Again".
    var loadError: LoadError?
    /// Asks the store whether focus mode blocks an address right now.
    @ObservationIgnored var isFocusBlocked: ((URL) -> Bool)?
    /// Shows the list of saved logins under the key button.
    var isLoginPickerShown = false
    /// Set once Vela has filled (or tried to fill) a login on this page, so
    /// clicking around the form doesn't keep asking for Touch ID.
    var didAutoFill = false
    /// True once a password (not just a username) was filled on this page.
    @ObservationIgnored var didFillPassword = false
    /// Set while the tab shows Vela's image or video search grid instead of a page.
    var mediaSearch: MediaSearch?
    /// Set while Reader mode shows this page's article.
    var reader: ReaderArticle?
    /// The page's language code ("fr") when it isn't yours and can be translated.
    var pageLanguage: String?
    var translation: TranslationStatus = .none
    /// Bumped by the Translate button; the page's TranslationHost watches it.
    var translateRequests = 0

    /// A website asking to use your camera or microphone, waiting for your answer.
    var permissionRequest: PermissionRequest?
    /// True while the page is using your camera or microphone.
    var isUsingCamera = false
    var isUsingMicrophone = false
    /// True while a video or song on the page is playing with sound (the
    /// speaker on the tab). See MediaControls.swift.
    var isPlayingAudio = false
    /// Vela popped this tab's video out when you switched away, so it pops
    /// it back in when you return (PictureInPicture.swift).
    @ObservationIgnored var autoPoppedOut = false
    /// Muted with the speaker button on the tab. Stays muted on new pages.
    var isMuted = false
    /// Video and audio speed for this tab (1 = normal).
    var playbackRate: Double = 1
    /// Frames on the current page that have video or audio, so speed and
    /// mute reach players inside embeds too.
    @ObservationIgnored var mediaFrames: [String: WKFrameInfo] = [:]
    /// A sleeping tab's page was unloaded to free memory. It loads again,
    /// right where the address was, as soon as you open the tab.
    private(set) var isAsleep = false
    /// When you last looked at this tab (tab sleeping uses it).
    @ObservationIgnored var lastActive = Date()

    /// Page zoom: 1.0 is 100%. Change it with zoomIn(), zoomOut() or resetZoom().
    private(set) var zoom: Double = 1

    /// Called when a page asks to open a link in a new window/tab.
    @ObservationIgnored var onOpenInNewTab: (@MainActor (URL) -> Void)?
    /// Called when a page opens a new window (a link with target="_blank" or
    /// a sign-in pop-up). Must return a web view made with this exact configuration.
    @ObservationIgnored var onOpenWindow: (@MainActor (WKWebViewConfiguration, URL?) -> WKWebView?)?
    /// Called when the page closes its own window (window.close()).
    @ObservationIgnored var onCloseRequested: (@MainActor () -> Void)?
    /// Called when a page finishes loading (used to record History).
    @ObservationIgnored var onFinishLoading: (@MainActor () -> Void)?
    /// Called when the shield's page script spots a tracker.
    @ObservationIgnored var onTrackerFound: (@MainActor (String) -> Void)?
    /// Called when the ad blocker's lists stop a request.
    @ObservationIgnored var onAdBlocked: (@MainActor () -> Void)?
    /// Called when the shield stops a pop-up. The flag is true for a pop-under.
    @ObservationIgnored var onPopupBlocked: (@MainActor (URL?, Bool) -> Void)?
    /// Set when the page asked for a passkey, which Vela can't use (see
    /// Passkeys.swift). Shows the "Use a password or open in Safari" note.
    var passkeyAsked = false
    /// Shows a short notice over the page, like "Opened in Claude".
    @ObservationIgnored var onNotice: (@MainActor (String) -> Void)?
    /// Called when a link or page turns into a file download.
    @ObservationIgnored var onDownload: (@MainActor (WKDownload) -> Void)?
    /// Called when the page shows a password box. Passes the website's host.
    @ObservationIgnored var onLoginFormFound: (@MainActor (String) -> Void)?
    /// Called when you click into a login box. Passes the website's host.
    @ObservationIgnored var onLoginFieldFocused: (@MainActor (String) -> Void)?
    /// Called when you submit a login: host, username, password.
    @ObservationIgnored var onLoginSubmitted: (@MainActor (String, String, String) -> Void)?
    /// A page asked for the camera and/or microphone. Call the answer with true to allow.
    @ObservationIgnored var onMediaPermission: (@MainActor (String, [PermissionKind], @escaping @MainActor (Bool) -> Void) -> Void)?
    /// Asks Google Safe Browsing about an address (set by BrowserStore).
    @ObservationIgnored var checkThreat: (@MainActor (URL) async -> SafeBrowsingThreat?)?
    /// Reads your current privacy settings (set by BrowserStore).
    @ObservationIgnored var settings: @MainActor () -> PrivacySettings = { PrivacySettings() }

    /// The frame (page or embedded frame) that holds the login form.
    @ObservationIgnored fileprivate var loginFrame: WKFrameInfo?
    /// True when this page (or a frame inside it) showed a password box.
    /// Claude stays away from these pages.
    @ObservationIgnored fileprivate(set) var hasLoginForm = false
    /// The http:// address Vela switched to https://, until that loads or fails.
    @ObservationIgnored fileprivate var upgradedFrom: URL?
    /// The address Vela just reloaded without tracking tags (or with the
    /// privacy signal), so it isn't reloaded twice.
    @ObservationIgnored fileprivate var reissuedURL: URL?
    /// A 2FA code to type in once the site asks for it (after autofill).
    @ObservationIgnored var pendingCode: PendingCode?
    /// Dangerous links you chose to open anyway.
    @ObservationIgnored fileprivate var allowedDangerousURLs: Set<URL> = []
    /// The address Vela already retried once by itself after a hiccup, so a
    /// page that keeps failing shows the error instead of retrying forever.
    @ObservationIgnored fileprivate var retriedURL: URL?
    /// When the page's helper process last stopped (crashed), so a page that
    /// keeps crashing isn't reloaded forever.
    @ObservationIgnored fileprivate var recentCrashes: [Date] = []
    /// Page dialogs (alert, confirm, prompt) shown on this page, and whether
    /// you asked Vela to stop showing them.
    @ObservationIgnored fileprivate var dialogCount = 0
    @ObservationIgnored fileprivate var dialogsBlocked = false

    private let coordinator: TabCoordinator
    private let contentController: WKUserContentController
    /// The ad blocker's compiled lists (FilterLists.swift), and the ones
    /// attached to this tab right now. They're taken off on sites where
    /// you turned the ad blocker off.
    @ObservationIgnored private var filterLists: [WKContentRuleList] = []
    @ObservationIgnored private var attachedFilters: [WKContentRuleList] = []
    /// Pop-up windows share their opener's rules, so they don't manage their own.
    @ObservationIgnored private var managesFilters = true
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init(configuration: WKWebViewConfiguration, isPrivate: Bool = false, ruleList: WKContentRuleList?, privacy: PrivacySettings) {
        // Each tab gets its own "user content controller": the place where
        // blocking rules and our small page scripts are attached.
        let tabConfiguration = configuration.copy() as! WKWebViewConfiguration
        let contentController = WKUserContentController()
        if let ruleList { contentController.add(ruleList) }
        tabConfiguration.userContentController = contentController
        self.contentController = contentController

        webView = VelaWebView(frame: .zero, configuration: tabConfiguration)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        self.isPrivate = isPrivate
        coordinator = TabCoordinator()

        coordinator.tab = self
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        (webView as? VelaWebView)?.scriptMessageOwner = coordinator
        // Two mailboxes for messages from page scripts: one in the page's own
        // script world, one in Vela's private world that pages can't reach.
        contentController.add(WeakScriptMessageHandler(coordinator), name: ContentBlocker.messageName)
        contentController.add(WeakScriptMessageHandler(coordinator), contentWorld: .defaultClient, name: ContentBlocker.clientMessageName)
        installScripts(for: privacy)

        // Key-Value Observing (KVO): WebKit tells us whenever these change.
        observations = [
            watch(\.title),
            watch(\.url),
            watch(\.isLoading),
            watch(\.canGoBack),
            watch(\.canGoForward),
            watch(\.estimatedProgress),
            watch(\.cameraCaptureState),
            watch(\.microphoneCaptureState),
        ]
    }

    /// A tab for a window that a page opened, such as "Sign in with Google".
    ///
    /// **Why it's special:** WebKit links this window to the page that opened
    /// it (`window.opener`), so the sign-in pop-up can hand your login back to
    /// the site and close itself. That link only works if the new web view uses
    /// the *exact* configuration WebKit gives us, so this tab shares the opener's
    /// blocking rules, scripts and message mailboxes instead of making its own.
    init(popupConfiguration: WKWebViewConfiguration, isPrivate: Bool, url: URL?) {
        contentController = popupConfiguration.userContentController
        managesFilters = false
        webView = VelaWebView(frame: .zero, configuration: popupConfiguration)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        self.isPrivate = isPrivate
        coordinator = TabCoordinator()
        self.url = url

        coordinator.tab = self
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        (webView as? VelaWebView)?.scriptMessageOwner = coordinator

        observations = [
            watch(\.title),
            watch(\.url),
            watch(\.isLoading),
            watch(\.canGoBack),
            watch(\.canGoForward),
            watch(\.estimatedProgress),
            watch(\.cameraCaptureState),
            watch(\.microphoneCaptureState),
        ]
    }

    func load(_ url: URL) {
        isAsleep = false
        loadError = nil
        if focusBlocked != url { focusBlocked = nil }
        mediaSearch = nil
        reader = nil
        self.url = url
        syncFilters(for: url)
        if url.isFileURL {
            // A saved web page from your Mac (opened from Finder).
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            var request = URLRequest(url: url)
            if settings().globalPrivacyControl { request.setValue("1", forHTTPHeaderField: GlobalPrivacyControl.header) }
            webView.load(request)
        }
    }

    /// Swaps in a newly compiled set of blocking rules (or none).
    func apply(ruleList: WKContentRuleList?) {
        contentController.removeAllContentRuleLists()
        if let ruleList { contentController.add(ruleList) }
        attachedFilters = []
        syncFilters(for: webView.url ?? url)
    }

    /// Hands this tab the ad blocker's lists (empty when it's off).
    func apply(filterLists lists: [WKContentRuleList]) {
        guard managesFilters else { return }
        filterLists = lists
        syncFilters(for: webView.url ?? url)
    }

    /// Puts the ad blocker's lists on this tab, or takes them off, for the
    /// website it's about to show. Runs before each page loads.
    func syncFilters(for pageURL: URL?) {
        guard managesFilters else { return }
        let site = pageURL.map(BrowserStore.siteName)
        let wanted = settings().blocksAds(on: site) ? filterLists : []
        guard wanted.map(\.identifier) != attachedFilters.map(\.identifier) else { return }
        for list in attachedFilters { contentController.remove(list) }
        for list in wanted { contentController.add(list) }
        attachedFilters = wanted
    }

    /// (Re)adds Vela's page scripts. New scripts take effect on the next page load.
    func installScripts(for privacy: PrivacySettings) {
        contentController.removeAllUserScripts()
        contentController.addUserScript(ContentBlocker.popupGuardScript(
            popUnderProtection: privacy.blockingLevel != .off && privacy.popUnderProtection,
            blockNewTabs: privacy.blockPopups,
            allowedSites: privacy.popupAllowedSites,
            shieldsDownSites: privacy.shieldsDownSites
        ))
        contentController.addUserScript(ContentBlocker.trackerScanScript())
        if let cleaner = ContentBlocker.adCleanerScript(for: privacy) {
            contentController.addUserScript(cleaner)
        }
        contentController.addUserScript(LinkChecker.hoverScript())
        contentController.addUserScript(MediaControls.script())
        contentController.addUserScript(DarkMode.script())
        contentController.addUserScript(SiteBoosts.shared.script())
        contentController.addUserScript(PasswordScripts.loginScript())
        if !Passkeys.isAllowedByApple { contentController.addUserScript(Passkeys.script()) }
        if privacy.fingerprintProtection {
            contentController.addUserScript(Fingerprinting.script(shieldsDownSites: privacy.shieldsDownSites, signInSites: privacy.signInSites))
        }
        if privacy.globalPrivacyControl {
            contentController.addUserScript(GlobalPrivacyControl.script())
        }
        if privacy.dismissCookieBanners {
            contentController.addUserScript(CookieBanners.script(shieldsDownSites: privacy.shieldsDownSites))
        }
    }

    /// "Open Anyway" on the dangerous-link warning.
    func openDangerousLinkAnyway() {
        guard let warning = linkWarning else { return }
        allowedDangerousURLs.insert(warning.url)
        linkWarning = nil
        load(warning.url)
    }

    /// "Go Back" on the dangerous-link warning.
    func dismissLinkWarning() {
        linkWarning = nil
        url = webView.url // A brand-new tab goes back to the New Tab page.
    }

    /// Types a saved login into the page's login form.
    func fillLogin(username: String, password: String, for server: String) {
        // Only ever fill into the website the login was saved for. Prefer the
        // frame that showed the login form; fall back to the page itself.
        let frame: WKFrameInfo?
        if let loginFrame, PasswordVault.normalize(loginFrame.securityOrigin.host) == server {
            frame = loginFrame
        } else if let url, PasswordVault.normalize(url.host() ?? "") == server {
            frame = nil
        } else {
            return
        }
        didAutoFill = true
        // The frame could have moved to another site while you used Touch ID,
        // so the fill script checks the address again right before typing.
        let arguments: [String: Any] = ["username": username, "password": password, "site": server]
        webView.callAsyncJavaScript(
            PasswordScripts.fillFunction, arguments: arguments, in: frame, in: .defaultClient
        ) { [weak self] result in
            if case .success(let filled) = result, filled as? String == "password" {
                self?.didFillPassword = true
            }
            // The form's frame may have gone away (the page swapped it out).
            // Try once more in the page itself.
            guard case .failure = result, frame != nil, let self,
                  let url = self.url, PasswordVault.normalize(url.host() ?? "") == server else { return }
            self.webView.callAsyncJavaScript(
                PasswordScripts.fillFunction, arguments: arguments, in: nil, in: .defaultClient
            ) { [weak self] retry in
                if case .success(let filled) = retry, filled as? String == "password" {
                    self?.didFillPassword = true
                }
            }
        }
    }

    func setPopupsAllowed(_ allowed: Bool) {
        webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = allowed
    }

    // MARK: Sleeping tabs

    /// "Try Again" on the "This page didn't load" screen.
    func retryAfterError() {
        guard let failed = loadError?.url else { return }
        loadError = nil
        retriedURL = nil
        recentCrashes = []
        webView.load(URLRequest(url: failed))
    }

    /// Unloads the page to free memory, keeping its address and title.
    func sleep() {
        guard !isAsleep, url != nil, mediaSearch == nil, reader == nil else { return }
        isAsleep = true
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    /// A small picture of the page, shown when you hover over the tab.
    /// Kept in memory only.
    var preview: NSImage?
    @ObservationIgnored private var previewTakenAt: Date?
    @ObservationIgnored private var previewURL: URL?

    /// Takes the hover picture while the page is on screen.
    func capturePreview() {
        guard url != nil, !isAsleep, webView.window != nil else { return }
        // Taking a picture makes the page draw itself again. Doing that on
        // every tab switch slowed switching down, so a picture less than
        // 30 seconds old is kept.
        if let taken = previewTakenAt, Date().timeIntervalSince(taken) < 30, previewURL == url { return }
        previewTakenAt = Date()
        previewURL = url
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = 360
        webView.takeSnapshot(with: configuration) { [weak self] image, _ in
            if let image { self?.preview = image }
        }
    }

    /// Starts loading a sleeping tab's page while your pointer rests on its
    /// tab, so it's ready (or nearly) by the time you click.
    func prepareToShow() {
        guard isAsleep else { return }
        lastActive = Date() // so the sleep timer doesn't put it straight back
        wake()
    }

    /// Loads a sleeping tab's page again.
    func wake() {
        guard isAsleep, let url else { return }
        // If the page is still in this tab's history (it was put to sleep,
        // not restored from last session), step back to it. That keeps your
        // Back and Forward history the way it was.
        if let previous = webView.backForwardList.backItem, previous.url == url,
           webView.backForwardList.currentItem?.url.scheme == "about" {
            isAsleep = false
            webView.goBack()
        } else {
            load(url)
        }
    }

    /// A tab brought back from your last session. It stays asleep (nothing
    /// loads) until you open it, so restoring 30 tabs is instant.
    func restoreAsleep(url: URL, title: String) {
        self.url = url
        self.title = title.isEmpty ? BrowserStore.siteName(url) : title
        isAsleep = true
    }

    /// Stops the camera and microphone for this tab (the red icon on the tab).
    func stopCapture() {
        webView.setCameraCaptureState(.none, completionHandler: nil)
        webView.setMicrophoneCaptureState(.none, completionHandler: nil)
    }

    // MARK: Picture in picture and private email

    /// Moves the page's video into a small floating window, or back.
    /// Returns what happened: "on", "off", "none" (no video) or "unsupported".
    func togglePictureInPicture() async -> String {
        let body = """
        const videos = [...document.querySelectorAll('video')].filter((v) => v.readyState > 0 || v.currentSrc);
        if (!videos.length) return 'none';
        const playing = videos.find((v) => !v.paused);
        const video = playing || videos.sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0];
        video.disablePictureInPicture = false;
        video.removeAttribute('disablepictureinpicture');
        if (video.webkitPresentationMode === 'picture-in-picture' || document.pictureInPictureElement === video) {
          if (video.webkitSetPresentationMode) video.webkitSetPresentationMode('inline');
          else await document.exitPictureInPicture();
          return 'off';
        }
        if (video.webkitSupportsPresentationMode && video.webkitSupportsPresentationMode('picture-in-picture')) {
          video.webkitSetPresentationMode('picture-in-picture');
          return 'on';
        }
        if (document.pictureInPictureEnabled) { await video.requestPictureInPicture(); return 'on'; }
        return 'unsupported';
        """
        return (try? await runScript(body, arguments: [:])) as? String ?? "unsupported"
    }

    /// Types an email address into the box you're in (or the page's email
    /// box). Returns true if it found somewhere to put it.
    func fillEmail(_ address: String) async -> Bool {
        let body = """
        const usable = (el) => el && el.tagName === 'INPUT' && !el.disabled && !el.readOnly
          && !['password', 'hidden', 'checkbox', 'radio', 'submit', 'button'].includes((el.type || '').toLowerCase());
        let field = document.activeElement;
        if (!usable(field)) {
          field = [...document.querySelectorAll('input[type="email"], input[name*="email" i], input[autocomplete="email"]')]
            .find((el) => usable(el) && el.offsetParent !== null);
        }
        if (!field) return false;
        const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
        setter.call(field, address);
        field.dispatchEvent(new Event('input', { bubbles: true }));
        field.dispatchEvent(new Event('change', { bubbles: true }));
        field.focus();
        return true;
        """
        return (try? await runScript(body, arguments: ["address": address])) as? Bool ?? false
    }

    /// Runs JavaScript in Vela's private script world (pages can't see it).
    func runScript(_ body: String, arguments: [String: Any]) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .defaultClient) { result in
                switch result {
                case .success(let value): continuation.resume(returning: value)
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
        }
    }

    /// A new page started: forget the previous page's shield stats.
    fileprivate func resetPageStats() {
        trackersFound = []
        popupsBlocked = []
        adsBlocked = 0
        hoveredLink = nil
        savedLogins = []
        isLoginPickerShown = false
        didAutoFill = false
        didFillPassword = false
        loginFrame = nil
        hasLoginForm = false
        // A question from the previous page no longer applies.
        permissionRequest?.answer(false)
        permissionRequest = nil
    }

    func zoomIn() { setZoom(zoom + 0.1) }
    func zoomOut() { setZoom(zoom - 0.1) }
    func resetZoom() { setZoom(1) }

    private func setZoom(_ value: Double) {
        // Round to whole percents so 0.1 steps don't drift (e.g. 1.2000000002).
        zoom = (min(max(value, 0.5), 3) * 100).rounded() / 100
        webView.pageZoom = zoom
    }

    private func watch<Value>(_ keyPath: KeyPath<WKWebView, Value>) -> NSKeyValueObservation {
        webView.observe(keyPath, options: [.new]) { [weak self] _, _ in
            // WebKit reports changes on the main thread, which is where UI state lives.
            MainActor.assumeIsolated { self?.syncFromWebView() }
        }
    }

    /// Copies the web view's current state into our observable properties.
    ///
    /// This runs many times while a page loads (every progress step). Each
    /// value is only set when it actually changed: setting it, even to the
    /// same value, makes the tab bar and toolbar redraw.
    private func syncFromWebView() {
        setIfChanged(\.isUsingCamera, webView.cameraCaptureState != .none)
        setIfChanged(\.isUsingMicrophone, webView.microphoneCaptureState != .none)
        setIfChanged(\.isLoading, webView.isLoading)
        // Progress moves in small steps; the bar can't show less than 1%.
        let newProgress = webView.estimatedProgress
        if abs(newProgress - progress) >= 0.01 || newProgress == 1 || newProgress == 0 {
            setIfChanged(\.progress, newProgress)
        }
        // A sleeping tab keeps showing the page it had, not the empty page.
        guard !isAsleep else { return }
        if let current = webView.url { setIfChanged(\.url, current) }
        let pageTitle = webView.title ?? ""
        if let mediaSearch {
            setIfChanged(\.title, mediaSearch.title)
        } else if !pageTitle.isEmpty {
            setIfChanged(\.title, pageTitle)
        } else if let url {
            setIfChanged(\.title, BrowserStore.siteName(url))
        }
        setIfChanged(\.canGoBack, webView.canGoBack)
        // The empty page a tab slept on stays in its history after it wakes.
        // It isn't a real page, so Forward doesn't count it.
        setIfChanged(\.canGoForward, webView.canGoForward && webView.backForwardList.forwardItem?.url.scheme != "about")
    }

    private func setIfChanged<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<BrowserTab, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }
}

/// Receives callbacks from WebKit for one tab: new windows, navigation
/// decisions, downloads and messages from Vela's page scripts.
@MainActor
final class TabCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    weak var tab: BrowserTab?

    // MARK: New windows and pop-ups

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let tab else { return nil }
        let url = navigationAction.request.url
        let settings = tab.settings()

        // A pop-up that goes straight to an app (claude://, slack://, ...):
        // hand it to the app instead of opening an empty tab.
        if let url, ExternalApps.isExternal(url) {
            openInApp(url, from: webView, tab: tab)
            return nil
        }

        // Pop-under protection: never open a new tab straight to an ad network.
        if settings.blockingLevel != .off, settings.popUnderProtection, shieldsUp(for: tab, settings),
           let url, let host = url.host(), ContentBlocker.isTracker(host) {
            tab.onPopupBlocked?(url, true)
            return nil
        }
        // A page may open a new tab or window only right after you clicked
        // or pressed a key in it. Tabs a site opens by itself (on a timer,
        // when the page loads, or seconds after a click) are stopped, and
        // the "New tab blocked" notice lets you allow it once or always.
        if !settings.allowsPopups(on: tab.url.map(BrowserStore.siteName)),
           let velaView = webView as? VelaWebView, !velaView.hadRecentUserInput {
            tab.onPopupBlocked?(url, false)
            return nil
        }
        // Open the new window as a tab that stays linked to this page.
        return tab.onOpenWindow?(configuration, url)
    }

    /// A page asked for the camera or microphone. Vela uses your remembered
    /// answer for the site, or asks you with a banner over the page.
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        guard let tab, let ask = tab.onMediaPermission else {
            decisionHandler(.deny)
            return
        }
        let kinds: [PermissionKind] = switch type {
        case .camera: [.camera]
        case .microphone: [.microphone]
        default: [.camera, .microphone]
        }
        ask(PermissionKind.siteName(origin.host), kinds) { allowed in
            decisionHandler(allowed ? .grant : .deny)
        }
    }

    /// The page called window.close(), e.g. a sign-in pop-up that's finished.
    func webViewDidClose(_ webView: WKWebView) {
        tab?.onCloseRequested?()
    }

    // MARK: File picker and page dialogs
    //
    // WebKit doesn't show these by itself: the browser has to. Without them,
    // "Choose File" / "Upload" buttons did nothing, and pages' alert(),
    // confirm() ("Are you sure?") and prompt() boxes were silently skipped.

    /// A page's "Choose File" / upload button: shows the Mac's file picker
    /// as a sheet on Vela's window.
    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo
    ) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.resolvesAliases = true
        panel.prompt = "Choose"
        panel.message = "Choose a file to send to \(frame.securityOrigin.host)"
        guard let window = await windowWhenShown(webView) else { return nil }
        let response = await panel.beginSheetModal(for: window)
        return response == .OK ? panel.urls : nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo
    ) async {
        let alert = Self.pageAlert(message, from: frame)
        alert.addButton(withTitle: "OK")
        _ = await present(alert, on: webView)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo
    ) async -> Bool {
        let alert = Self.pageAlert(message, from: frame)
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return await present(alert, on: webView) == .alertFirstButtonReturn
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        let alert = Self.pageAlert(prompt, from: frame)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return await present(alert, on: webView) == .alertFirstButtonReturn ? field.stringValue : nil
    }

    /// A dialog that says which website is asking, so a page can't pretend
    /// to be Vela or another site.
    private static func pageAlert(_ message: String, from frame: WKFrameInfo) -> NSAlert {
        let alert = NSAlert()
        let host = frame.securityOrigin.host
        alert.messageText = host.isEmpty ? "This page says" : "\(host) says"
        alert.informativeText = String(message.prefix(2000))
        alert.alertStyle = .informational
        return alert
    }

    /// Shows a page's dialog on its own tab.
    ///
    /// A tab in the background waits until you open it (like Safari), instead
    /// of a box that freezes every Vela window. From the second dialog on a
    /// page there's a "Don't show more messages from this page" box, so a
    /// page can't trap you with one dialog after another. Returns nil when
    /// the dialog wasn't shown.
    private func present(_ alert: NSAlert, on webView: WKWebView) async -> NSApplication.ModalResponse? {
        guard let count = countDialog() else { return nil }
        if count > 1 {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Don't show more messages from this page"
        }
        // (The tab is only held weakly while waiting, so closing it ends the wait.)
        guard let window = await windowWhenShown(webView), tab?.dialogsBlocked == false else { return nil }
        let response = await alert.beginSheetModal(for: window)
        if alert.suppressionButton?.state == .on { tab?.dialogsBlocked = true }
        return response
    }

    /// Counts a dialog on this page. Nil if the page's dialogs are blocked.
    private func countDialog() -> Int? {
        guard let tab, !tab.dialogsBlocked else { return nil }
        tab.dialogCount += 1
        return tab.dialogCount
    }

    /// The window the page is in, waiting while its tab is in the
    /// background. Nil if the tab closes first.
    private func windowWhenShown(_ webView: WKWebView) async -> NSWindow? {
        while true {
            if let window = webView.window { return window }
            guard tab != nil, !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    // MARK: Navigation decisions

    /// Asked before every page (and frame) loads. This is where JavaScript gets
    /// switched off for "Block all JavaScript", the link checker stops dangerous
    /// pages, and "download this" links become downloads.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard let tab else { return (.allow, preferences) }
        let settings = tab.settings()

        if navigationAction.shouldPerformDownload {
            return (.download, preferences)
        }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true

        // Sign-in hand-off to a desktop app: the page (or a redirect) sends
        // you to claude://, slack://, zoommtg:// and so on. WebKit can't show
        // those, so they go to macOS, which opens the app. A hidden frame may
        // only do this right after you clicked, so ads can't launch apps.
        if let url = navigationAction.request.url, ExternalApps.isExternal(url) {
            let clicked = (webView as? VelaWebView)?.hadRecentUserInput ?? false
            if isMainFrame || clicked || navigationAction.navigationType == .linkActivated {
                openInApp(url, from: webView, tab: tab)
            }
            return (.cancel, preferences)
        }
        let pageURL = isMainFrame ? navigationAction.request.url : webView.url

        // Forward (or a swipe) into the empty page a tab slept on: stay put.
        if isMainFrame, navigationAction.navigationType == .backForward, !tab.isAsleep,
           navigationAction.request.url?.absoluteString == "about:blank" {
            return (.cancel, preferences)
        }

        // Focus mode: show "Stay focused" instead of a distracting site.
        if isMainFrame, let url = navigationAction.request.url, tab.isFocusBlocked?(url) == true {
            tab.focusBlocked = url
            return (.cancel, preferences)
        }

        // Hardening: a web page may never open files on your Mac (file://).
        // Files you open yourself from Finder still work, because those
        // don't come from a web page. (sourceFrame can be missing for pages
        // you typed, so it's read carefully.)
        if navigationAction.request.url?.isFileURL == true,
           let source = navigationAction.value(forKey: "sourceFrame") as? WKFrameInfo,
           ["http", "https"].contains(source.request.url?.scheme?.lowercased() ?? "") {
            return (.cancel, preferences)
        }

        // HTTPS-Only: try the secure version of an http:// address first.
        // If that fails, show "Not Secure" and let you decide.
        if isMainFrame, settings.httpsOnly, let url = navigationAction.request.url,
           url.scheme?.lowercased() == "http", let host = url.host(), !HTTPSOnly.isLocal(host),
           !settings.httpAllowedSites.contains(BrowserStore.siteName(url)) {
            if tab.upgradedFrom == url {
                // The secure version already failed: ask.
                tab.upgradedFrom = nil
                tab.httpsWarning = url
                return (.cancel, preferences)
            }
            if let secure = HTTPSOnly.secureVersion(of: url) {
                tab.upgradedFrom = url
                tab.httpsWarning = nil
                Task { @MainActor in webView.load(URLRequest(url: secure)) }
                return (.cancel, preferences)
            }
        }
        // Tracking tags and Global Privacy Control: load a clean address,
        // with the "don't sell my data" header, instead.
        if isMainFrame, let url = navigationAction.request.url,
           (navigationAction.request.httpMethod ?? "GET").uppercased() == "GET",
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           navigationAction.navigationType != .backForward, navigationAction.navigationType != .reload,
           !settings.shieldsDownSites.contains(BrowserStore.siteName(url)),
           tab.reissuedURL != url,
           // A "#section" link on the same page must not reload it.
           url.withoutFragment != webView.url?.withoutFragment {
            // Only when there are tracking tags to remove. (Vela used to also
            // reload every link to another site just to add the privacy
            // header. That threw away where you came from, which banks and
            // sign-in pages check, so some logins failed. Sites still see
            // the signal through navigator.globalPrivacyControl.)
            // Sign-in services are left alone: their addresses carry one-time
            // codes that must arrive exactly as sent.
            let host = url.host()?.lowercased() ?? ""
            let isSignIn = (ContentBlocker.signInDomains + settings.signInSites).contains { host == $0 || host.hasSuffix("." + $0) }
            let cleaned = settings.stripTrackingParameters && !isSignIn ? TrackingParameters.clean(url) : nil
            // If a site insists on its tags (it redirects straight back to
            // them), let it be rather than loop.
            if let target = cleaned, target != tab.reissuedURL {
                var request = URLRequest(url: target)
                if settings.globalPrivacyControl { request.setValue("1", forHTTPHeaderField: GlobalPrivacyControl.header) }
                // Keep telling the site which website you came from (just the
                // website, never the full address), like a normal link would.
                if let from = webView.url, from.scheme?.lowercased() == "https",
                   target.scheme?.lowercased() == "https", let origin = from.host() {
                    request.setValue("https://\(origin)/", forHTTPHeaderField: "Referer")
                }
                tab.reissuedURL = target
                Task { @MainActor in webView.load(request) }
                return (.cancel, preferences)
            }
        }

        let site = pageURL.map(BrowserStore.siteName)
        preferences.allowsContentJavaScript = settings.scriptLevel(for: site) != .blockAll
        // Lockdown Mode for sites you've chosen (Site Settings or the shield).
        preferences.isLockdownModeEnabled = site.map { settings.lockdownSites.contains($0) } ?? false

        if isMainFrame, let url = navigationAction.request.url {
            let isRevisit = navigationAction.navigationType == .backForward || navigationAction.navigationType == .reload
            if settings.linkCheckerEnabled, settings.warnBeforeDangerousLinks, !isRevisit,
               !tab.allowedDangerousURLs.contains(url) {
                let report = LinkChecker.check(url)
                if report.verdict == .dangerous {
                    tab.linkWarning = LinkWarning(url: url, report: report)
                    return (.cancel, preferences)
                }
            }
            // Google Safe Browsing: known malware and phishing sites.
            // The page starts loading right away and the check runs next to
            // it, instead of the page waiting (up to 2 seconds) for Google on
            // every step. Sign-ins and bank logins bounce through several
            // addresses in a row, and those waits added up until some gave up.
            // If Google does flag the address, the page is stopped and the
            // warning covers it before you can type anything.
            // Private tabs skip it, so their addresses never go to Google.
            // (Apple's own fraudulent-site warning still covers them.)
            if settings.safeBrowsingEnabled, !tab.isPrivate, !isRevisit, !tab.allowedDangerousURLs.contains(url),
               let check = tab.checkThreat {
                Task { @MainActor [weak tab, weak webView] in
                    guard let threat = await check(url), let tab, let webView else { return }
                    // Only if you're still on that page.
                    guard webView.url?.host() == url.host() || webView.url == nil else { return }
                    webView.stopLoading()
                    var report = LinkReport()
                    report.flag(.dangerous, threat.reason)
                    tab.linkWarning = LinkWarning(url: url, report: report)
                }
            }
            tab.linkWarning = nil
            // The ad blocker: on or off for the site that's about to load.
            tab.syncFilters(for: url)
        }
        return (.allow, preferences)
    }

    /// Asked when the server answers. Files a page can't display become downloads.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        let isAttachment = (navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?
            .lowercased().hasPrefix("attachment") ?? false

        if navigationResponse.isForMainFrame {
            return (isAttachment || !navigationResponse.canShowMIMEType) ? .download : .allow
        }
        // Hidden frames can't start downloads (a common "drive-by download" trick).
        return navigationResponse.canShowMIMEType && !isAttachment ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        tab?.onDownload?(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        tab?.onDownload?(download)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        tab?.loadError = nil
        tab?.upgradedFrom = nil
        tab?.reissuedURL = nil
        tab?.resetPageStats()
        tab?.dialogCount = 0
        tab?.dialogsBlocked = false
        tab?.mediaFrames = [:]
        tab?.isPlayingAudio = false
        tab?.passkeyAsked = false
        // Pop-ups: your per-site choice (Site Settings) or the global switch.
        if let tab {
            tab.setPopupsAllowed(tab.settings().allowsPopups(on: webView.url.map(BrowserStore.siteName)))
        }
    }

    /// A page failed before anything appeared. If it was the secure version
    /// Vela tried for an http:// address, show the "Not Secure" warning.
    /// Otherwise retry once after a hiccup, or explain what went wrong.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard let tab else { return }
        let error = error as NSError
        // Backup for app links WebKit refused before Vela could see them
        // ("The URL can't be shown").
        if error.domain == "WebKitErrorDomain", error.code == 101,
           let failed = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL, ExternalApps.isExternal(failed) {
            openInApp(failed, from: webView, tab: tab)
            return
        }
        if LoadError.isHarmless(error) { return }
        if let original = tab.upgradedFrom,
           let failed = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL,
           failed.scheme?.lowercased() == "https", failed.host() == original.host() {
            tab.upgradedFrom = nil
            tab.httpsWarning = original
            return
        }
        handleFailure(error, in: webView, tab: tab)
    }

    /// A page failed after it started showing (the connection dropped).
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let tab else { return }
        let error = error as NSError
        if LoadError.isHarmless(error) { return }
        handleFailure(error, in: webView, tab: tab)
    }

    /// Secure sites (banks especially) sometimes drop the first connection,
    /// for example right after your Mac wakes or switches Wi-Fi. Safari
    /// quietly tries again once; so does Vela. If it fails again, the page
    /// says what happened, with a Try Again button, instead of staying blank.
    private func handleFailure(_ error: NSError, in webView: WKWebView, tab: BrowserTab) {
        let failed = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView.url ?? tab.url
        guard let failed else { return }
        if LoadError.isTemporary(error), tab.retriedURL != failed {
            tab.retriedURL = failed
            Task { @MainActor [weak webView] in
                try? await Task.sleep(for: .milliseconds(400))
                webView?.load(URLRequest(url: failed))
            }
            return
        }
        tab.retriedURL = nil
        tab.loadError = LoadError(url: failed, error: error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        tab?.retriedURL = nil
        tab?.onFinishLoading?()
    }

    /// The page's helper process stopped (macOS ran low on memory, or the
    /// page crashed). Without this the tab just goes blank; reload it instead.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let tab, !tab.isAsleep else { return }
        // Three crashes in a minute: stop and explain, instead of reloading
        // a broken page over and over.
        let now = Date()
        tab.recentCrashes = tab.recentCrashes.filter { now.timeIntervalSince($0) < 60 } + [now]
        if tab.recentCrashes.count >= 3, let url = webView.url ?? tab.url {
            tab.loadError = LoadError(url: url, error: NSError(domain: LoadError.crashDomain, code: 1))
            return
        }
        if webView.url != nil {
            webView.reload()
        } else if let url = tab.url {
            webView.load(URLRequest(url: url))
        }
    }

    // MARK: Ad blocker count

    /// WebKit tells Safari-style browsers each time a content blocker list
    /// stops something (it's how Safari's Privacy Report counts). Vela uses
    /// it to count what the ad blocker's lists stopped on each page.
    /// (This is a WebKit method without public documentation, so it's
    /// written defensively: if a future macOS stops calling it, only the
    /// count stops; blocking itself is unaffected.)
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func contentRuleListPerformedAction(_ webView: WKWebView, identifier: String?, action: NSObject?, url: URL?) {
        guard let identifier, identifier.hasPrefix("vela.filters."), let action, let tab else { return }
        let blockedKey = "blockedLoad"
        guard action.responds(to: NSSelectorFromString(blockedKey)),
              (action.value(forKey: blockedKey) as? Bool) == true else { return }
        tab.adsBlocked += 1
        tab.onAdBlocked?()
    }

    // MARK: Messages from page scripts

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // A tab opened from this one (a new-tab link or a sign-in pop-up)
        // shares this tab's mailboxes. Hand its messages to that tab, so its
        // logins, sound and link checks show up there, not here.
        if let owner = (message.webView as? VelaWebView)?.scriptMessageOwner, owner !== self {
            owner.userContentController(userContentController, didReceive: message)
            return
        }
        guard let tab, let body = message.body as? [String: Any], let type = body["type"] as? String else { return }

        if message.name == ContentBlocker.clientMessageName {
            handleClientMessage(type, body: body, frame: message.frameInfo, tab: tab)
            return
        }
        switch type {
        case "tracker":
            if let domain = body["domain"] as? String { tab.onTrackerFound?(domain) }
        case "popup":
            let address = body["url"] as? String ?? ""
            let isPopUnder = body["popunder"] as? Bool ?? false
            tab.onPopupBlocked?(URL(string: address), isPopUnder)
        case "passkey":
            tab.passkeyAsked = true
        default:
            break
        }
    }

    /// Messages from Vela's private script world (link hover and passwords).
    private func handleClientMessage(_ type: String, body: [String: Any], frame: WKFrameInfo, tab: BrowserTab) {
        // The website a message really came from, according to WebKit, not the page.
        let origin = frame.securityOrigin
        let isSecure = origin.protocol == "https" || origin.host == "localhost"

        switch type {
        case "hover":
            guard frame.isMainFrame, tab.settings().linkCheckerEnabled else { return }
            let address = String((body["url"] as? String ?? "").prefix(4096))
            tab.hoveredLink = address.isEmpty ? nil : URL(string: address)
        case "media":
            tab.mediaChanged(isAudible: body["audible"] as? Bool ?? false, in: frame)
        case "loginForm":
            guard isSecure else { return }
            tab.loginFrame = frame
            if body["hasPassword"] as? Bool == true { tab.hasLoginForm = true }
            // "Email first, password next" pages: Vela filled the email, and
            // now the password box appeared. Allow one more fill for it.
            if body["hasPassword"] as? Bool == true, !tab.didFillPassword { tab.didAutoFill = false }
            tab.onLoginFormFound?(origin.host)
        case "loginFieldFocused":
            guard isSecure else { return }
            tab.loginFrame = frame
            tab.onLoginFieldFocused?(origin.host)
        case "credentials":
            guard isSecure,
                  let username = body["username"] as? String,
                  let password = body["password"] as? String,
                  username.count <= 512, password.count <= 1024 else { return }
            tab.onLoginSubmitted?(origin.host, username, password)
        default:
            break
        }
    }

    /// Passes an app's address (claude://...) to macOS. See ExternalApps.swift.
    private func openInApp(_ url: URL, from webView: WKWebView, tab: BrowserTab) {
        ExternalApps.open(url, from: webView.url ?? tab.url, in: webView, isPrivate: tab.isPrivate,
                          onNotice: { [weak tab] text in tab?.onNotice?(text) })
    }

    private func shieldsUp(for tab: BrowserTab, _ settings: PrivacySettings) -> Bool {
        settings.shieldsUp(on: tab.url.map(BrowserStore.siteName))
    }
}

/// WebKit keeps a strong hold on message handlers, which would keep a closed
/// tab alive forever. This small go-between holds the real handler weakly.
@MainActor
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// HTTPS-Only mode helpers.
enum HTTPSOnly {
    /// Addresses on your own Mac or home network often have no https
    /// version, so they're left alone.
    static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased()
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") || !host.contains(".") {
            return true
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }

    static func secureVersion(of url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "https"
        if components.port == 80 { components.port = nil }
        return components.url
    }
}
