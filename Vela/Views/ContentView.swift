import SwiftUI

/// The whole browser window, top to bottom:
/// tab strip → toolbar → bookmarks bar → (find bar) → sidebar + the page +
/// Claude → the Spotify bar.
struct ContentView: View {
    @Environment(BrowserStore.self) private var store
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var store = store
        @Bindable var play = store.play

        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if store.verticalTabs {
                    WindowDragBar()
                } else {
                    TabStripView()
                }
                ToolbarView()
                    .zIndex(1)
                if Appearance.shared.settings.showBookmarksBar {
                    BookmarksBarView()
                }
                if store.isFindBarVisible, let tab = store.selectedTab, tab.url != nil {
                    Rectangle().fill(Nightglass.stroke).frame(height: 1)
                    FindBar(tab: tab)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .background(VisualEffectBackground())
            .overlay(alignment: .bottom) {
                Rectangle().fill(Nightglass.stroke).frame(height: 1)
            }
            // Draw above the page, so address bar suggestions can hang over it.
            .zIndex(1)

            HStack(spacing: 0) {
                if store.verticalTabs {
                    VerticalTabsView()
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                if store.isSidebarVisible {
                    SidebarView()
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }

                // Split view: two pages side by side. The one you're typing
                // in gets the full page area; the other is a SplitPane.
                if let partner = store.splitPartner, let focused = store.selectedTab {
                    let focusedIsLeft = store.splitPair?.left == focused.id
                    HStack(spacing: 0) {
                        if focusedIsLeft {
                            PageArea().overlay(alignment: .top) { focusLine }
                            Rectangle().fill(Nightglass.stroke).frame(width: 1)
                            SplitPane(tab: partner)
                        } else {
                            SplitPane(tab: partner)
                            Rectangle().fill(Nightglass.stroke).frame(width: 1)
                            PageArea().overlay(alignment: .top) { focusLine }
                        }
                    }
                } else {
                    PageArea()
                }

                if store.isWebPanelVisible {
                    WebPanelView()
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                if store.isClaudePanelVisible {
                    ClaudePanel()
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .sheet(isPresented: $store.isPasswordsVisible) {
                PasswordsView()
            }

            if store.spotify.isBarVisible {
                SpotifyBar()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .ignoresSafeArea()
        .background(Nightglass.background)
        .onAppear { SettingsPane.opener = openSettings }
        .background { KeyboardWatcher() }
        // Tints Vela with the album art while Spotify plays (Play).
        .background { MoodThemeWatcher() }
        // Confetti, "Badge earned!" banners and other Play moments.
        .overlay { PlayOverlay() }
        .sheet(isPresented: $play.isHubVisible) {
            PlayHub()
        }
        .sheet(isPresented: $play.isYearInReviewVisible) {
            YearInReviewView()
        }
        // The command bar (⌘K) floats over everything, near the top.
        .overlay(alignment: .top) {
            if store.isCommandBarVisible {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.3)
                        .contentShape(Rectangle())
                        .onTapGesture { store.isCommandBarVisible = false }
                    CommandBar()
                        .padding(.top, 90)
                }
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.isCommandBarVisible)
        // Tab search (⌥⌘F), the same way.
        .overlay(alignment: .top) {
            if store.isTabSearchVisible {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.3)
                        .contentShape(Rectangle())
                        .onTapGesture { store.isTabSearchVisible = false }
                    TabSearchView()
                        .padding(.top, 90)
                }
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.isTabSearchVisible)
        .animation(Nightglass.spring, value: store.isSidebarVisible)
        .animation(Nightglass.spring, value: store.verticalTabs)
        .animation(Nightglass.spring, value: store.splitPair)
        .animation(Nightglass.spring, value: store.isClaudePanelVisible)
        .animation(Nightglass.spring, value: store.isWebPanelVisible)
        .animation(Nightglass.spring, value: store.spotify.isBarVisible)
        .animation(Nightglass.spring, value: store.isFindBarVisible)
        .sheet(isPresented: $store.isCookieManagerVisible) {
            CookieManagerView()
        }
        .sheet(isPresented: $store.isSiteSettingsVisible) {
            SiteSettingsSheet()
        }
        .alert(
            downloadQuestion,
            isPresented: Binding(
                get: { store.downloadManager.pendingWarning != nil },
                set: { if !$0 { store.downloadManager.resolveWarning(false) } }
            )
        ) {
            Button("Download Anyway", role: .destructive) { store.downloadManager.resolveWarning(true) }
            Button("Cancel", role: .cancel) { store.downloadManager.resolveWarning(false) }
        } message: {
            Text(store.downloadManager.pendingWarning?.reason ?? "")
        }
    }

    /// Marks the page you're typing in when two are side by side.
    private var focusLine: some View {
        Rectangle().fill(Nightglass.accent.opacity(0.8)).frame(height: 2)
    }

    private var downloadQuestion: String {
        guard let warning = store.downloadManager.pendingWarning else { return "Download this file?" }
        return "Download “\(warning.filename)”?"
    }
}

/// The page itself, with everything that floats over it: the link bubble,
/// dangerous-link warnings, "Save password?", "Pop-up blocked" and Claude's
/// quick answers.
private struct PageArea: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        ZStack {
            NightglassBackdrop()
            if let tab = store.selectedTab {
                if let blocked = tab.focusBlocked {
                    FocusBlockedView(tab: tab, url: blocked)
                        .id(tab.id)
                        .transition(.opacity)
                } else if let search = tab.mediaSearch {
                    MediaSearchView(tab: tab, search: search)
                        .id(tab.id)
                        .transition(.opacity)
                } else if let article = tab.reader {
                    ReaderView(tab: tab, article: article)
                        .id(tab.id)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if tab.url == nil {
                    // A moving background you unlocked in Play, if you picked one.
                    PlayBackdropLayer()
                    NewTabPage(tab: tab)
                        .transition(.opacity)
                } else {
                    // `.id` gives each tab its own view, so switching tabs swaps web views.
                    WebViewContainer(webView: tab.webView)
                        .id(tab.id)
                        .background { TranslationHost(tab: tab).id(tab.id) }
                    if let warning = tab.linkWarning {
                        LinkWarningView(tab: tab, warning: warning)
                            .transition(.opacity)
                    } else if let insecure = tab.httpsWarning {
                        HTTPSWarningView(tab: tab, url: insecure)
                            .transition(.opacity)
                    } else if let failure = tab.loadError {
                        LoadErrorView(tab: tab, failure: failure)
                            .transition(.opacity)
                    }
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let tab = store.selectedTab, let link = tab.hoveredLink, tab.linkWarning == nil {
                LinkStatusBubble(url: link)
                    .padding(10)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: store.selectedTab?.hoveredLink)
        .overlay(alignment: .bottom) {
            if store.readAloudPlayer.state != .idle {
                ReadAloudBar()
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Nightglass.spring, value: store.readAloudPlayer.state)
        .overlay(alignment: .topTrailing) {
            if let prompt = store.passwordPrompt, prompt.tabID == store.selectedTabID {
                PasswordSaveBanner(prompt: prompt)
                    .padding(14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Nightglass.spring, value: store.passwordPrompt)
        .overlay(alignment: .top) {
            if let request = store.extensions.requests.first(where: { $0.tabID == nil || $0.tabID == store.selectedTabID }) {
                ExtensionAccessBanner(request: request)
                    .padding(14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Nightglass.spring, value: store.extensions.requests)
        .overlay(alignment: .topLeading) {
            if let tab = store.selectedTab, let request = tab.permissionRequest {
                PermissionBanner(tab: tab, request: request)
                    .padding(14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Nightglass.spring, value: store.selectedTab?.permissionRequest)
        .animation(.easeOut(duration: 0.2), value: store.selectedTab?.url == nil)
        .animation(.easeOut(duration: 0.2), value: store.selectedTab?.mediaSearch == nil)
        .animation(Nightglass.spring, value: store.selectedTab?.reader)
        .overlay(alignment: .bottom) {
            if let notice = store.pageNotice {
                Label(notice, systemImage: "info.circle")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Nightglass.text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .glassPanel(cornerRadius: 12)
                    .padding(.bottom, 70)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Nightglass.spring, value: store.pageNotice)
        .overlay(alignment: .bottom) {
            if let popup = store.blockedPopup, popup.tabID == store.selectedTabID {
                PopupBlockedToast(popup: popup)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Nightglass.spring, value: store.blockedPopup)
        .overlay(alignment: .bottom) {
            if let tab = store.selectedTab, tab.passkeyAsked, store.blockedPopup?.tabID != tab.id {
                PasskeyToast(tab: tab)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Nightglass.spring, value: store.selectedTab?.passkeyAsked)
        .overlay(alignment: .topTrailing) {
            if let tab = store.selectedTab, tab.mediaSearch == nil, store.passwordPrompt?.tabID != tab.id,
               let query = BrowserStore.duckDuckGoQuery(tab.url) {
                MediaSearchPill(tab: tab, query: query)
                    .padding(14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Nightglass.spring, value: store.selectedTab?.url)
        // "Pop Out" on a YouTube video while it plays (PictureInPicture.swift).
        .overlay(alignment: .bottomTrailing) {
            if let tab = store.selectedTab, tab.isPlayingAudio, tab.reader == nil,
               BrowserStore.isYouTubeVideo(tab.url) {
                PopOutVideoPill()
                    .padding(16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Nightglass.spring, value: store.selectedTab?.isPlayingAudio)
        .overlay(alignment: .top) {
            if let answer = store.claude.quickAnswer {
                QuickAnswerCard(answer: answer)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Nightglass.spring, value: store.claude.quickAnswer?.id)
        // Agent Mode: a glow around the page and a bar with Stop while Claude works.
        .overlay {
            if store.claude.isAgentRunning {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Nightglass.claude.opacity(0.7), lineWidth: 2)
                    .shadow(color: Nightglass.claude.opacity(0.6), radius: 8)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if store.claude.isAgentRunning {
                AgentStatusBar()
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Nightglass.spring, value: store.claude.isAgentRunning)
        .overlay {
            if let preview = store.linkPreview {
                LinkPreviewCard(preview: preview)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.linkPreview?.id)
    }
}
