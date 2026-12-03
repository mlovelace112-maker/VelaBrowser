import AppKit
import SwiftUI

// Picture in picture for page videos (YouTube and any other site) and a
// floating Spotify mini player.
//
// **Videos** use macOS's own picture-in-picture window, the same one Safari
// uses: it floats above every app, can be moved to any corner and resized.
// New here: when a video is playing and you switch to another tab, it pops
// out by itself, and pops back in when you return (Settings ▸ General ▸
// Tabs to turn that off). YouTube pages also get a "Pop Out" button.
//
// **Spotify** gets a small always-on-top window of its own with the album
// art and controls (View ▸ Spotify Mini Player, ⌥⇧⌘S).

extension BrowserTab {
    /// Pops the playing video out into the floating window, if one is
    /// playing and isn't already out. Returns true if it did.
    func popOutPlayingVideo() async -> Bool {
        let body = """
        const playing = [...document.querySelectorAll('video')].find((v) =>
          !v.paused && !v.ended && v.readyState > 2 && v.clientWidth * v.clientHeight > 40000);
        if (!playing) return false;
        if (playing.webkitPresentationMode === 'picture-in-picture' || document.pictureInPictureElement === playing) return false;
        playing.disablePictureInPicture = false;
        playing.removeAttribute('disablepictureinpicture');
        if (playing.webkitSupportsPresentationMode && playing.webkitSupportsPresentationMode('picture-in-picture')) {
          playing.webkitSetPresentationMode('picture-in-picture');
          return true;
        }
        if (document.pictureInPictureEnabled) { await playing.requestPictureInPicture(); return true; }
        return false;
        """
        return (try? await runScript(body, arguments: [:])) as? Bool ?? false
    }

    /// Brings a popped-out video back into the page.
    func bringVideoBack() async {
        let body = """
        for (const v of document.querySelectorAll('video')) {
          if (v.webkitPresentationMode === 'picture-in-picture' && v.webkitSetPresentationMode) v.webkitSetPresentationMode('inline');
        }
        if (document.pictureInPictureElement) await document.exitPictureInPicture();
        return true;
        """
        _ = try? await runScript(body, arguments: [:])
    }
}

extension BrowserStore {
    /// Settings ▸ General ▸ Tabs: pop playing videos out when you switch tabs.
    static var autoPictureInPicture: Bool {
        get { UserDefaults.standard.object(forKey: "vela.autoPictureInPicture") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "vela.autoPictureInPicture") }
    }

    /// Called when you switch tabs: the tab you left pops its playing video
    /// out; the tab you came back to takes back a video it popped out.
    func handlePictureInPicture(leaving old: BrowserTab?, entering new: BrowserTab?) {
        guard Self.autoPictureInPicture else { return }
        if let old, old.id != new?.id, old.isPlayingAudio, !old.isAsleep, old.url != nil {
            Task {
                if await old.popOutPlayingVideo() { old.autoPoppedOut = true }
            }
        }
        if let new, new.autoPoppedOut {
            new.autoPoppedOut = false
            Task { await new.bringVideoBack() }
        }
    }
}

/// "Pop Out" over YouTube videos: the video floats in its own window.
struct PopOutVideoPill: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        Button {
            Task { await store.togglePictureInPicture() }
        } label: {
            Label("Pop Out", systemImage: "pip.enter")
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 11)
                .frame(height: 28)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Nightglass.text)
        .glassPanel(cornerRadius: 14)
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        .help("Float this video in a window that stays on top (⌥⌘V)")
    }
}

// MARK: - Spotify mini player

/// A small floating window with the song, album art and controls. It stays
/// on top while you browse (and, by default, over other apps too).
@MainActor
final class SpotifyMiniPlayer {
    private var panel: NSPanel?
    private weak var store: BrowserStore?

    var isVisible: Bool { panel?.isVisible ?? false }

    /// Settings ▸ Spotify: float over other apps, or only over Vela.
    static var floatsOverOtherApps: Bool {
        get { UserDefaults.standard.object(forKey: "vela.miniPlayerOverApps") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "vela.miniPlayerOverApps")
            NotificationCenter.default.post(name: .velaMiniPlayerSettingChanged, object: nil)
        }
    }

    func toggle(store: BrowserStore) {
        if isVisible { close() } else { show(store: store) }
    }

    func show(store: BrowserStore) {
        self.store = store
        if panel == nil { panel = makePanel(store: store) }
        applyFloating()
        panel?.orderFrontRegardless()
    }

    func close() {
        panel?.orderOut(nil)
    }

    func applyFloating() {
        guard let panel else { return }
        // Over other apps: stays visible when you click away from Vela and
        // on every desktop. Only over Vela: hides when Vela isn't in front.
        let overApps = Self.floatsOverOtherApps
        panel.hidesOnDeactivate = !overApps
        panel.collectionBehavior = overApps
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            : [.fullScreenAuxiliary]
    }

    private func makePanel(store: BrowserStore) -> NSPanel {
        let size = NSSize(width: 300, height: 104)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView:
            SpotifyMiniPlayerView(close: { [weak self] in self?.close() })
                .environment(store)
                .preferredColorScheme(.dark)
        )
        // Bottom-right corner of the screen, like a video's PiP window.
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 24, y: screen.minY + 24))
        }
        panel.setFrameAutosaveName("VelaSpotifyMiniPlayer")
        NotificationCenter.default.addObserver(forName: .velaMiniPlayerSettingChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyFloating() }
        }
        return panel
    }
}

extension Notification.Name {
    static let velaMiniPlayerSettingChanged = Notification.Name("VelaMiniPlayerSettingChanged")
}

struct SpotifyMiniPlayerView: View {
    @Environment(BrowserStore.self) private var store
    let close: () -> Void
    @State private var isHovering = false

    var body: some View {
        let spotify = store.spotify
        ZStack(alignment: .topTrailing) {
            HStack(spacing: 12) {
                CoverArt(url: spotify.track?.artURL, size: 72)
                    .scaleEffect(spotify.isPlaying ? 1 : 0.94)
                    .animation(Nightglass.spring, value: spotify.isPlaying)
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(spotify.track?.title ?? (spotify.isConnected ? "Nothing playing" : "Spotify isn't connected"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Nightglass.text)
                            .lineLimit(1)
                        Text(spotify.track?.artist ?? (spotify.isConnected ? "Pick something in Vela's player" : "Connect in Vela's Spotify bar"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Nightglass.mutedText)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Button { Task { await spotify.previous() } } label: { Image(systemName: "backward.fill") }
                            .buttonStyle(IconButtonStyle(size: 26))
                        Button { Task { await spotify.togglePlay() } } label: {
                            Image(systemName: spotify.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Color(hex: 0x0B0B12))
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Nightglass.spotify))
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(.plain)
                        Button { Task { await spotify.next() } } label: { Image(systemName: "forward.fill") }
                            .buttonStyle(IconButtonStyle(size: 26))
                    }
                    .disabled(!spotify.isConnected)
                    MiniProgress(spotify: spotify)
                }
                Spacer(minLength: 0)
            }
            .padding(14)

            if isHovering {
                HStack(spacing: 2) {
                    Button {
                        NSApp.activate()
                        store.spotify.isBarVisible = true
                        close()
                    } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(IconButtonStyle(size: 20))
                        .help("Back to Vela's Spotify bar")
                    Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(IconButtonStyle(size: 20))
                        .help("Close the mini player")
                }
                .padding(6)
                .transition(.opacity)
            }
        }
        .frame(width: 300, height: 104)
        .background(VisualEffectBackground())
        .background(Nightglass.background.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
    }
}

private struct MiniProgress: View {
    let spotify: SpotifyPlayer

    var body: some View {
        // Ticks only while music plays (an hour apart is "not at all").
        TimelineView(.periodic(from: .now, by: spotify.isPlaying ? 1 : 3_600)) { context in
            let duration = max(spotify.track?.duration ?? 1, 1)
            let fraction = min(1, spotify.position(at: context.date) / duration)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule()
                        .fill(LinearGradient(colors: [Nightglass.spotify, Nightglass.accent], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geometry.size.width * fraction)
                }
            }
        }
        .frame(height: 3)
        .frame(maxWidth: 170)
    }
}
