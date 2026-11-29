import CryptoKit
import Foundation
import Observation
import WebKit

/// Vela's built-in ad and content blocker: EasyList and EasyPrivacy, the
/// same community lists uBlock Origin and Adblock Plus use (about 140,000
/// rules), turned into WebKit's fast content blocker.
///
/// **How it fits with the shield:** the shield (ContentBlocker.swift) has a
/// short hand-picked list of the worst trackers and pop-up networks. These
/// lists go much further: they know thousands of ad servers and the boxes
/// ads leave behind on specific sites. Both run together.
///
/// **Updates:** a copy of each list ships inside Vela, so blocking works
/// from the first launch, even offline. Every few days Vela downloads the
/// newest version (list makers update them daily), converts it and swaps
/// it in. Converted rules are saved, so later launches start instantly.
///
/// **Per site:** turning the ad blocker off for a site (shield panel) takes
/// these lists off that site's tabs; nothing has to be rebuilt.
@MainActor
@Observable
final class FilterLists {
    struct Source: Identifiable {
        let id: String
        let title: String
        let detail: String
        let urls: [URL]
        /// A copy ships inside Vela (Vela/FilterLists/<id>.txt).
        let isBundled: Bool
    }

    static let easyList = Source(
        id: "easylist", title: "EasyList", detail: "Ads",
        urls: [URL(string: "https://easylist.to/easylist/easylist.txt")!,
               URL(string: "https://raw.githubusercontent.com/easylist/easylist/gh-pages/easylist.txt")!],
        isBundled: true
    )
    static let easyPrivacy = Source(
        id: "easyprivacy", title: "EasyPrivacy", detail: "Trackers and analytics",
        urls: [URL(string: "https://easylist.to/easylist/easyprivacy.txt")!,
               URL(string: "https://raw.githubusercontent.com/easylist/easylist/gh-pages/easyprivacy.txt")!],
        isBundled: true
    )
    static let annoyances = Source(
        id: "fanboy-annoyance", title: "Fanboy's Annoyances", detail: "Cookie notices, chat bubbles, newsletter pop-ups",
        urls: [URL(string: "https://easylist.to/easylist/fanboy-annoyance.txt")!,
               URL(string: "https://raw.githubusercontent.com/easylist/easylist/gh-pages/fanboy-annoyance.txt")!],
        isBundled: false
    )

    enum State: Equatable {
        case off
        case building
        case ready
        case failed(String)
    }

    /// The compiled lists every tab uses (empty while building or when off).
    private(set) var ruleLists: [WKContentRuleList] = []
    private(set) var state: State = .off
    /// How many rules are in use.
    private(set) var ruleCount = 0
    /// Rules WebKit couldn't use (left out).
    private(set) var droppedCount = 0
    private(set) var isDownloading = false
    /// "Last modified" dates of the lists in use, by list id.
    private(set) var versions: [String: String] = [:]
    /// When the lists were last downloaded (nil: still the copies that came with Vela).
    private(set) var lastDownloaded: Date? = UserDefaults.standard.object(forKey: "vela.filterListsDownloaded") as? Date
    var downloadMessage: String?

    /// Called whenever `ruleLists` changes, so the store can hand them to tabs.
    @ObservationIgnored var onChange: (@MainActor () -> Void)?
    @ObservationIgnored private var buildTask: Task<Void, Never>?
    @ObservationIgnored private var enabledIDs: [String] = []
    @ObservationIgnored private var extraExceptions: [String] = []

    /// Lists are downloaded again when they're older than this (EasyList
    /// itself says "expires in 4 days").
    static let refreshInterval: TimeInterval = 4 * 24 * 60 * 60

    private static let identifierPrefix = "vela.filters."
    private static let manifestKey = "vela.filterListsManifest"

    private static var folder: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela/FilterLists", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func sources(for settings: PrivacySettings) -> [Source] {
        guard settings.filterListsEnabled else { return [] }
        return [easyList, easyPrivacy] + (settings.annoyanceListEnabled ? [annoyances] : [])
    }

    // MARK: - Building

    /// Gets the lists ready for these settings: opens the saved compiled
    /// rules if nothing changed, otherwise converts and compiles again.
    /// `exceptDomains` are sites the lists must never block (sign-in services).
    func prepare(for settings: PrivacySettings, exceptDomains: [String]) {
        let sources = Self.sources(for: settings)
        let ids = sources.map(\.id)
        guard ids != enabledIDs || exceptDomains != extraExceptions || state == .off || isFailed else { return }
        enabledIDs = ids
        extraExceptions = exceptDomains
        buildTask?.cancel()
        guard !sources.isEmpty else {
            ruleLists = []
            ruleCount = 0
            state = .off
            onChange?()
            return
        }
        state = .building
        buildTask = Task { await build(sources) }
    }

    private var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    private func build(_ sources: [Source]) async {
        // 1. Read each list: the newest download, or the copy inside Vela.
        var texts: [String] = []
        var versions: [String: String] = [:]
        for source in sources {
            var text = Self.savedText(for: source)
            if text == nil { text = await download(source) }
            guard let text else { continue }
            texts.append(text)
            versions[source.id] = Self.lastModified(in: text)
        }
        self.versions = versions
        guard !Task.isCancelled else { return }
        guard !texts.isEmpty else {
            state = .failed("The ad-blocking lists couldn't be loaded. Check your connection and try Update Now.")
            return
        }

        // 2. Same lists as last time? Open the saved compiled rules (instant).
        let store = WKContentRuleListStore.default()!
        let exceptions = extraExceptions
        let key = Self.fingerprint(texts, exceptions: exceptions)
        if let manifest = UserDefaults.standard.dictionary(forKey: Self.manifestKey),
           manifest["key"] as? String == key, let ids = manifest["ids"] as? [String], !ids.isEmpty {
            var lists: [WKContentRuleList] = []
            for id in ids {
                guard let list = await Self.lookUp(id, in: store) else { break }
                lists.append(list)
            }
            if lists.count == ids.count {
                finish(lists, ruleCount: manifest["rules"] as? Int ?? 0, dropped: manifest["dropped"] as? Int ?? 0)
                return
            }
        }

        // 3. Convert (in the background: it's ~140,000 lines) and compile.
        let output = await Task.detached(priority: .utility) { () -> FilterListConverter.Output in
            var combined = FilterListConverter.Output()
            for text in texts {
                let part = FilterListConverter.convert(text)
                combined.blockRules += part.blockRules
                combined.hidingRules += part.hidingRules
                combined.exceptionRules += part.exceptionRules
                combined.skipped += part.skipped
            }
            // Sign-in services ("Sign in with Google" and friends) are never
            // blocked, or logging in to sites breaks.
            for domain in exceptions {
                combined.exceptionRules.append([
                    "trigger": ["url-filter": FilterLists.pattern(for: domain)],
                    "action": ["type": "ignore-previous-rules"],
                ])
            }
            return combined
        }.value
        guard !Task.isCancelled else { return }

        var bad: [[String: Any]] = []
        let goodExceptions = await FilterListCompiler.usableRules(output.exceptionRules, store: store, badRules: &bad)
        var lists: [WKContentRuleList] = []
        var ids: [String] = []
        var dropped = bad.count
        let bodies = FilterListConverter.bodies(output, exceptionCount: goodExceptions.count)
        for (index, body) in bodies.enumerated() {
            guard !Task.isCancelled else { return }
            let result = await FilterListCompiler.compile(
                body: body, exceptions: goodExceptions,
                identifier: Self.identifierPrefix + String(key.prefix(12)) + ".\(index)", store: store
            )
            lists += result.lists
            ids += result.lists.map(\.identifier)
            dropped += result.droppedRules
        }
        guard !lists.isEmpty else {
            state = .failed("WebKit couldn't use the ad-blocking lists.")
            return
        }
        let total = output.blockRules.count + output.hidingRules.count + output.exceptionRules.count - dropped
        UserDefaults.standard.set(["key": key, "ids": ids, "rules": total, "dropped": dropped], forKey: Self.manifestKey)
        if dropped > 0 { NSLog("Vela: %d filter rules couldn't be used and were left out", dropped) }
        await Self.removeOldLists(keeping: Set(ids), in: store)
        finish(lists, ruleCount: total, dropped: dropped)
    }

    private func finish(_ lists: [WKContentRuleList], ruleCount: Int, dropped: Int) {
        ruleLists = lists
        self.ruleCount = ruleCount
        droppedCount = dropped
        state = .ready
        onChange?()
    }

    /// A short name for "these exact lists, converted this way".
    private static func fingerprint(_ texts: [String], exceptions: [String]) -> String {
        var hasher = SHA256()
        hasher.update(data: Data("v\(FilterListConverter.version)|\(exceptions.joined(separator: ","))".utf8))
        for text in texts { hasher.update(data: Data(text.utf8)) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func lookUp(_ identifier: String, in store: WKContentRuleListStore) async -> WKContentRuleList? {
        await withCheckedContinuation { (continuation: CheckedContinuation<WKContentRuleList?, Never>) in
            store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in continuation.resume(returning: list) }
        }
    }

    /// Deletes compiled lists from older versions of the filter lists.
    private static func removeOldLists(keeping current: Set<String>, in store: WKContentRuleListStore) async {
        let identifiers = await withCheckedContinuation { (continuation: CheckedContinuation<[String], Never>) in
            store.getAvailableContentRuleListIdentifiers { continuation.resume(returning: $0 ?? []) }
        }
        for identifier in identifiers where identifier.hasPrefix(identifierPrefix) && !current.contains(identifier) {
            store.removeContentRuleList(forIdentifier: identifier) { _ in }
        }
    }

    /// A WebKit pattern matching a domain and its subdomains.
    nonisolated static func pattern(for domain: String) -> String {
        "^[^:]+://+([^:/]+\\.)?" + domain.replacingOccurrences(of: ".", with: "\\.") + "[:/]"
    }

    // MARK: - Downloading newer lists

    /// Downloads newer lists if the ones in use are more than 4 days old.
    func updateIfDue(for settings: PrivacySettings, exceptDomains: [String]) async {
        guard settings.filterListsEnabled, !isDownloading else { return }
        if let lastDownloaded, Date().timeIntervalSince(lastDownloaded) < Self.refreshInterval { return }
        await updateNow(for: settings, exceptDomains: exceptDomains)
    }

    /// Settings ▸ Privacy ▸ Update Now.
    func updateNow(for settings: PrivacySettings, exceptDomains: [String]) async {
        guard !isDownloading else { return }
        isDownloading = true
        downloadMessage = nil
        defer { isDownloading = false }
        var changed = false
        var failed = false
        for source in Self.sources(for: settings) {
            let before = Self.savedText(for: source)
            if let text = await download(source) {
                if text != before { changed = true }
            } else {
                failed = true
            }
        }
        if !failed {
            lastDownloaded = Date()
            UserDefaults.standard.set(lastDownloaded, forKey: "vela.filterListsDownloaded")
        }
        downloadMessage = failed ? "Couldn't reach the list servers. Vela keeps using the lists it has." : nil
        if changed {
            enabledIDs = [] // forces a rebuild with the new text
            prepare(for: settings, exceptDomains: exceptDomains)
        }
    }

    /// Fetches one list and saves it, if it looks like a real filter list.
    private func download(_ source: Source) async -> String? {
        for url in source.urls {
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count < 20_000_000,
                  let text = String(data: data, encoding: .utf8),
                  text.hasPrefix("[Adblock Plus"),
                  text.utf8.reduce(0, { $1 == 10 ? $0 + 1 : $0 }) > 1_000 else { continue }
            try? data.write(to: Self.folder.appendingPathComponent(source.id + ".txt"), options: .atomic)
            return text
        }
        return nil
    }

    /// The newest copy of a list: downloaded, or else the one inside Vela.
    private static func savedText(for source: Source) -> String? {
        let downloaded = folder.appendingPathComponent(source.id + ".txt")
        if let text = try? String(contentsOf: downloaded, encoding: .utf8) { return text }
        guard source.isBundled, let bundled = Bundle.main.url(forResource: source.id, withExtension: "txt") else { return nil }
        return try? String(contentsOf: bundled, encoding: .utf8)
    }

    /// The "! Last modified: …" line near the top of a list.
    private static func lastModified(in text: String) -> String? {
        var result: String?
        var count = 0
        text.enumerateLines { line, stop in
            count += 1
            if line.hasPrefix("! Last modified:") {
                result = line.dropFirst("! Last modified:".count).trimmingCharacters(in: .whitespaces)
                stop = true
            }
            if count > 30 { stop = true }
        }
        return result
    }
}
