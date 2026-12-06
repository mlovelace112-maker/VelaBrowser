import AppKit
import Observation
import SwiftUI

// MARK: - Settings

/// How the New Tab page's background photos work (Settings ▸ Appearance ▸
/// New Tab background). Saved between launches.
struct NewTabBackgroundSettings: Codable, Equatable {
    enum Source: String, Codable, CaseIterable, Identifiable {
        /// Plain Nightglass, no photo.
        case off
        /// Bing Images, searched for your topics.
        case topics
        /// Bing's "photo of the day" collection from around the world.
        case bingDaily

        var id: String { rawValue }

        var name: String {
            switch self {
            case .off: "Off"
            case .topics: "Bing Images for my topics"
            case .bingDaily: "Bing photos of the day"
            }
        }
    }

    static let defaultTopics = ["nature landscapes", "mountains", "ocean", "space", "night city skyline"]

    var source: Source = .topics
    var topics: [String] = Self.defaultTopics
    /// How much darker the photo is made so the search box stays readable, 0 to 0.85.
    var dim: Double = 0.35
    /// How blurry the photo is, in points (0 = sharp).
    var blur: Double = 0
    /// The small "Photo: … · site" line at the bottom of the page.
    var showCredit = true
    /// Private tabs stay plain dark unless this is on.
    var inPrivateTabs = false

    init() {}

    // Written by hand so settings saved by an older Vela (missing a field)
    // still load: anything missing gets its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = NewTabBackgroundSettings()
        source = (try? c.decodeIfPresent(Source.self, forKey: .source)) ?? defaults.source
        topics = (try? c.decodeIfPresent([String].self, forKey: .topics)) ?? defaults.topics
        dim = (try? c.decodeIfPresent(Double.self, forKey: .dim)) ?? defaults.dim
        blur = (try? c.decodeIfPresent(Double.self, forKey: .blur)) ?? defaults.blur
        showCredit = (try? c.decodeIfPresent(Bool.self, forKey: .showCredit)) ?? defaults.showCredit
        inPrivateTabs = (try? c.decodeIfPresent(Bool.self, forKey: .inPrivateTabs)) ?? defaults.inPrivateTabs
    }
}

/// One background photo and where it came from.
struct BackgroundPhoto: Equatable {
    /// The full-size picture.
    let image: URL
    /// A smaller copy hosted by Bing, used if the full-size one won't load.
    let fallback: URL?
    let title: String
    /// The page the photo comes from (opened when you click the credit).
    let page: URL?
    /// Who or what to credit, like "unsplash.com" or "© Photographer/Getty".
    let credit: String
}

// MARK: - The photo supply

/// Hands every New Tab page its own photo from Bing.
///
/// **How it works:** Vela keeps a "pool" of photo addresses, filled by
/// searching Bing Images (through DuckDuckGo, the same way Vela's own image
/// search works, with no cookies) for one of your topics, or from Bing's
/// photo-of-the-day archive. It downloads the next photo or two ahead of time,
/// so a new tab shows its picture right away. Each tab remembers the photo it
/// got, so switching away and back doesn't change it.
@MainActor
@Observable
final class NewTabBackgrounds {
    static let shared = NewTabBackgrounds()

    var settings: NewTabBackgroundSettings {
        didSet {
            save()
            if settings.source != oldValue.source || settings.topics != oldValue.topics {
                startOver()
            }
        }
    }

    /// The photo each tab is showing, by tab id.
    private(set) var assigned: [UUID: Loaded] = [:]
    /// True while a tab is waiting for its first photo.
    private(set) var isLoading = false
    /// Set when Bing couldn't be reached.
    private(set) var error: String?

    struct Loaded: Equatable {
        let photo: BackgroundPhoto
        let image: NSImage
        static func == (a: Loaded, b: Loaded) -> Bool { a.photo == b.photo && a.image === b.image }
    }

    /// Photo addresses not shown yet.
    @ObservationIgnored private var pool: [BackgroundPhoto] = []
    /// Photos already downloaded and waiting for the next new tab.
    @ObservationIgnored private var ready: [Loaded] = []
    /// Addresses already used, so the same photo doesn't come back soon.
    @ObservationIgnored private var seen: Set<URL> = []
    /// Tabs in the order they got a photo (to forget old ones and save memory).
    @ObservationIgnored private var order: [UUID] = []
    /// Tabs waiting for a photo.
    @ObservationIgnored private var waiting: [UUID] = []
    /// Where each topic's search left off, so the next search brings new photos.
    @ObservationIgnored private var nextPage: [String: String] = [:]
    @ObservationIgnored private var token: (topic: String, value: String)?
    @ObservationIgnored private var filling: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    /// How many photos to keep downloaded ahead of time.
    private let readyAhead = 2
    /// Tabs whose photo stays in memory; older ones get a new photo if you go back.
    private let remembered = 16

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(NewTabBackgroundSettings.self, from: data) {
            settings = saved
        } else {
            settings = NewTabBackgroundSettings()
        }
    }

    // MARK: Asking for photos

    func isOn(for tab: BrowserTab) -> Bool {
        // Lean mode: no photo, so nothing to download or keep in memory.
        settings.source != .off && (!tab.isPrivate || settings.inPrivateTabs) && !Energy.shared.dropsNewTabPhoto
    }

    /// Called when a New Tab page appears. Gives the tab a photo if it has none.
    func prepare(for tabID: UUID) {
        guard settings.source != .off, assigned[tabID] == nil else { return }
        if !ready.isEmpty {
            assign(ready.removeFirst(), to: tabID)
        } else if !waiting.contains(tabID) {
            waiting.append(tabID)
            isLoading = true
        }
        topUp()
    }

    /// The "Next picture" button: swaps this tab's photo for a new one.
    func next(for tabID: UUID) {
        assigned[tabID] = nil
        order.removeAll { $0 == tabID }
        prepare(for: tabID)
    }

    /// Throws everything away and starts again (after changing topics).
    func startOver() {
        generation += 1
        filling?.cancel()
        filling = nil
        pool = []
        ready = []
        nextPage = [:]
        token = nil
        error = nil
        let tabs = order
        assigned = [:]
        order = []
        waiting = []
        isLoading = false
        guard settings.source != .off else { return }
        // Tabs showing a photo right now get one from the new topics.
        for tab in tabs { prepare(for: tab) }
    }

    private func assign(_ loaded: Loaded, to tabID: UUID) {
        withAnimation(.easeInOut(duration: 0.6)) { assigned[tabID] = loaded }
        order.append(tabID)
        if order.count > remembered {
            assigned[order.removeFirst()] = nil
        }
    }

    // MARK: Filling the pool

    /// Keeps `ready` full and hands photos to waiting tabs. Only one runs at a time.
    private func topUp() {
        guard filling == nil, settings.source != .off,
              ready.count < readyAhead || !waiting.isEmpty else { return }
        let generation = generation
        filling = Task {
            var failures = 0
            while !Task.isCancelled, generation == self.generation,
                  self.ready.count < self.readyAhead || !self.waiting.isEmpty {
                if self.pool.isEmpty {
                    do {
                        try await self.refill()
                    } catch {
                        failures += 1
                        if failures >= 3 { break }
                        continue
                    }
                    if self.pool.isEmpty { failures += 1; if failures >= 3 { break } }
                    continue
                }
                let photo = self.pool.removeFirst()
                guard let image = await Self.download(photo) else { continue }
                guard generation == self.generation else { return }
                let loaded = Loaded(photo: photo, image: image)
                self.error = nil
                if !self.waiting.isEmpty {
                    self.assign(loaded, to: self.waiting.removeFirst())
                } else {
                    self.ready.append(loaded)
                }
            }
            guard generation == self.generation else { return }
            if !self.waiting.isEmpty {
                self.error = "Couldn't load a background from Bing. Check your connection."
                self.waiting = []
            }
            self.isLoading = false
            self.filling = nil
        }
    }

    /// Adds more photo addresses to the pool.
    private func refill() async throws {
        let found: [BackgroundPhoto]
        switch settings.source {
        case .off: return
        case .topics: found = try await searchTopic()
        case .bingDaily: found = try await BingDaily.photos()
        }
        let fresh = found.filter { !seen.contains($0.image) }
        // When everything has been seen, start the cycle again rather than run dry.
        if fresh.isEmpty, !found.isEmpty, settings.source == .bingDaily {
            seen = []
            pool += found.shuffled()
        } else {
            pool += fresh.shuffled()
        }
        for photo in pool { seen.insert(photo.image) }
        if seen.count > 2000 { seen = Set(pool.map(\.image)) }
    }

    /// Searches Bing Images for one of your topics (a different one each time).
    private func searchTopic() async throws -> [BackgroundPhoto] {
        let topics = settings.topics
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let topic = (topics.isEmpty ? NewTabBackgroundSettings.defaultTopics : topics).randomElement() else { return [] }
        let query = "\(topic) wallpaper"

        if token?.topic != query {
            let value = try await DuckDuckGoMedia.token(for: query)
            token = (query, value)
        }
        guard let token else { return [] }
        let page: (results: [ImageResult], next: String?)
        do {
            // Ask for wallpaper-size, wide pictures.
            page = try await DuckDuckGoMedia.images(
                query, token: token.value, next: nextPage[query], filter: "size:Wallpaper,,,layout:Wide,,")
        } catch {
            self.token = nil // tokens expire; get a fresh one next time
            throw error
        }
        let results = page.results
        nextPage[query] = page.next
        // Keep only big, landscape-shaped photos, so they fill the window well.
        let wide = results.filter { $0.width >= 1600 && Double($0.width) >= Double($0.height) * 1.25 }
        return (wide.isEmpty ? results.filter { $0.width >= $0.height } : wide).map { result in
            BackgroundPhoto(
                image: result.image,
                fallback: Self.bingCopy(of: result.thumbnail),
                title: result.title,
                page: result.page,
                credit: result.source
            )
        }
    }

    /// Bing keeps its own copy of every result; asking for it at window size
    /// is a good fallback when the original site is slow or blocks downloads.
    private static func bingCopy(of thumbnail: URL) -> URL? {
        guard var components = URLComponents(url: thumbnail, resolvingAgainstBaseURL: false),
              components.host?.hasSuffix("bing.net") == true else { return thumbnail }
        var items = (components.queryItems ?? []).filter { !["w", "h", "c"].contains($0.name) }
        items += [URLQueryItem(name: "w", value: "1920"), URLQueryItem(name: "h", value: "1080"), URLQueryItem(name: "c", value: "7")]
        components.queryItems = items
        return components.url
    }

    // MARK: Downloading

    /// A cookie-free session, so the photo sites can't follow you around.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    /// Downloads a photo (or its Bing copy), and shrinks it to at most
    /// 2560 pixels wide so it doesn't use much memory.
    private static func download(_ photo: BackgroundPhoto) async -> NSImage? {
        for url in [photo.image, photo.fallback].compactMap({ $0 }) where url.scheme == "https" {
            var request = URLRequest(url: url)
            request.setValue(SafariIdentity.desktop, forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count > 20_000, data.count < 40_000_000 else { continue }
            let image = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2560,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }.value
            // Skip tiny pictures; they'd look blurry stretched across a window.
            guard let image, image.width >= 1000 else { continue }
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
        return nil
    }

    // MARK: Saving

    private static let key = "vela.newTabBackgrounds"

    private func save() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

// MARK: - Bing photo of the day

/// Bing's home page photos. Bing shows a different one every day in each
/// country, and keeps the last couple of weeks, so asking several countries
/// gives plenty of variety.
@MainActor
enum BingDaily {
    private static let markets = ["en-US", "en-GB", "en-CA", "en-AU", "en-IN", "de-DE", "fr-FR", "ja-JP", "es-ES", "it-IT", "pt-BR", "zh-CN"]

    static func photos() async throws -> [BackgroundPhoto] {
        var photos: [BackgroundPhoto] = []
        var bases = Set<String>()
        var lastError: Error?
        // A few countries at a time keeps each refill quick.
        for market in markets.shuffled().prefix(4) {
            for start in [0, 7] {
                var components = URLComponents(string: "https://www.bing.com/HPImageArchive.aspx")!
                components.queryItems = [
                    URLQueryItem(name: "format", value: "js"),
                    URLQueryItem(name: "idx", value: String(start)),
                    URLQueryItem(name: "n", value: "8"),
                    URLQueryItem(name: "mkt", value: market),
                ]
                do {
                    let (data, response) = try await URLSession(configuration: .ephemeral).data(from: components.url!)
                    guard (response as? HTTPURLResponse)?.statusCode == 200,
                          let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    for item in json["images"] as? [[String: Any]] ?? [] {
                        guard let base = item["urlbase"] as? String, base.hasPrefix("/"), bases.insert(base).inserted,
                              let full = URL(string: "https://www.bing.com\(base)_UHD.jpg") else { continue }
                        photos.append(BackgroundPhoto(
                            image: full,
                            fallback: URL(string: "https://www.bing.com\(base)_1920x1080.jpg"),
                            title: item["title"] as? String ?? "",
                            page: (item["copyrightlink"] as? String).flatMap(URL.init(string:)),
                            credit: item["copyright"] as? String ?? "Bing"
                        ))
                    }
                } catch {
                    lastError = error
                }
            }
        }
        if photos.isEmpty, let lastError { throw lastError }
        return photos
    }
}

// MARK: - Views

/// The photo behind a New Tab page, darkened (and blurred, if you like) so
/// the search box stays easy to read. Nothing when backgrounds are off.
struct NewTabBackgroundLayer: View {
    let tab: BrowserTab
    private var backgrounds: NewTabBackgrounds { .shared }

    var body: some View {
        let settings = backgrounds.settings
        ZStack {
            if backgrounds.isOn(for: tab), let loaded = backgrounds.assigned[tab.id] {
                // Color.clear takes the page's size; the photo fills it
                // without pushing the layout bigger.
                Color.clear
                    .overlay(
                        Image(nsImage: loaded.image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .blur(radius: settings.blur, opaque: true)
                    )
                    .clipped()
                    .overlay(Color.black.opacity(settings.dim))
                    // A soft shadow in the middle, right behind the search box.
                    .overlay(RadialGradient(colors: [.black.opacity(0.25), .clear],
                                            center: .center, startRadius: 0, endRadius: 520))
                    .id(loaded.image)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { if backgrounds.isOn(for: tab) { backgrounds.prepare(for: tab.id) } }
        .onChange(of: settings.source) { if backgrounds.isOn(for: tab) { backgrounds.prepare(for: tab.id) } }
    }
}

/// The corner of the New Tab page: who took the photo, and a button to
/// change the background.
struct NewTabBackgroundControls: View {
    let tab: BrowserTab
    @State private var showingOptions = false
    private var backgrounds: NewTabBackgrounds { .shared }

    var body: some View {
        let loaded = backgrounds.isOn(for: tab) ? backgrounds.assigned[tab.id] : nil
        HStack(alignment: .bottom, spacing: 10) {
            if let loaded, backgrounds.settings.showCredit {
                Button {
                    if let page = loaded.photo.page { tab.load(page) }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        if !loaded.photo.title.isEmpty {
                            Text(loaded.photo.title).lineLimit(1)
                        }
                        Text(loaded.photo.credit).lineLimit(1).opacity(0.75)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.85))
                    .shadow(color: .black.opacity(0.6), radius: 3)
                    .frame(maxWidth: 360, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(loaded.photo.page == nil)
                .help(loaded.photo.page == nil ? "" : "Open the page this photo comes from")
            }
            Spacer()
            if backgrounds.isOn(for: tab) {
                if backgrounds.isLoading, loaded == nil {
                    ProgressView().controlSize(.small)
                }
                Button { backgrounds.next(for: tab.id) } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(IconButtonStyle(size: 30))
                .background(Circle().fill(.ultraThinMaterial))
                .help("Next picture")
            }
            Button { showingOptions.toggle() } label: {
                Image(systemName: "photo.on.rectangle.angled")
            }
            .buttonStyle(IconButtonStyle(size: 30))
            .background(Circle().fill(.ultraThinMaterial))
            .help("Change the New Tab background")
            .popover(isPresented: $showingOptions, arrowEdge: .top) {
                NewTabBackgroundOptions(compact: true)
                    .padding(16)
                    .frame(width: 320)
            }
        }
        .padding(16)
        .overlay(alignment: .bottomTrailing) {
            if let error = backgrounds.error, backgrounds.isOn(for: tab), loaded == nil {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(Nightglass.caution)
                    .padding(.trailing, 100)
                    .padding(.bottom, 22)
            }
        }
    }
}

/// The background controls, shown in the New Tab page's popover and in
/// Settings ▸ Appearance.
struct NewTabBackgroundOptions: View {
    /// The popover version is laid out by hand; Settings uses form rows.
    var compact = false
    @State private var topicsDraft = ""
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var backgrounds = NewTabBackgrounds.shared
        let isOff = backgrounds.settings.source == .off

        VStack(alignment: .leading, spacing: 12) {
            if compact {
                Text("New Tab background").font(.headline)
            }
            Picker("Pictures", selection: $backgrounds.settings.source) {
                ForEach(NewTabBackgroundSettings.Source.allCases) { Text($0.name).tag($0) }
            }

            if backgrounds.settings.source == .topics {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Topics", text: $topicsDraft, prompt: Text("mountains, ocean, space"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveTopics)
                    Text("Separate topics with commas. Each new tab picks one. Press Return to use them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !isOff {
                LabeledContent("Darken") {
                    Slider(value: $backgrounds.settings.dim, in: 0...0.85).frame(width: compact ? 170 : 200)
                }
                LabeledContent("Blur") {
                    Slider(value: $backgrounds.settings.blur, in: 0...30).frame(width: compact ? 170 : 200)
                }
                Toggle("Show photo credit", isOn: $backgrounds.settings.showCredit)
                Toggle("Show in private tabs", isOn: $backgrounds.settings.inPrivateTabs)
            }

            if compact {
                Button("More in Settings…") { openSettings(.appearance) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
        .toggleStyle(.switch)
        .controlSize(compact ? .small : .regular)
        .onAppear { topicsDraft = backgrounds.settings.topics.joined(separator: ", ") }
        .onDisappear(perform: saveTopics)
    }

    private func saveTopics() {
        let topics = topicsDraft
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let newTopics = topics.isEmpty ? NewTabBackgroundSettings.defaultTopics : topics
        if newTopics != NewTabBackgrounds.shared.settings.topics {
            NewTabBackgrounds.shared.settings.topics = newTopics
        }
        topicsDraft = newTopics.joined(separator: ", ")
    }
}

/// Settings ▸ Appearance ▸ New Tab background.
struct NewTabBackgroundSettingsSection: View {
    var body: some View {
        Section {
            NewTabBackgroundOptions()
        } header: {
            Text("New Tab background")
        } footer: {
            Text("Every new tab gets a different photo from Bing. Photos are downloaded without cookies. The picture button in the corner of a new tab changes it.")
        }
    }
}
