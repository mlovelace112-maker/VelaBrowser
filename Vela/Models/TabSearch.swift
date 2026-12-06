import AppKit
import SwiftUI

/// Tab search: find an open tab by its title, its address, or the words on
/// the page (⌥⌘F, or type in the command bar ⌘K).
///
/// **How it stays private:** after each page loads, Vela copies the page's
/// visible text into memory (up to 20,000 characters per tab). Nothing is
/// written to disk and nothing leaves your Mac; the copy is dropped when
/// the tab closes or Vela quits. Pages with a password box aren't copied.
@MainActor
@Observable
final class TabIndex {
    struct Entry {
        let url: URL
        /// Lowercased page text, for matching.
        let lowered: String
        /// The page text as written, for showing a snippet.
        let text: String
    }

    @ObservationIgnored private(set) var entries: [UUID: Entry] = [:]
    /// Bumped whenever a page is indexed, so open search results refresh.
    private(set) var revision = 0

    static let textLimit = 20_000

    func store(_ text: String, url: URL, for tabID: UUID) {
        let cleaned = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let clipped = String(cleaned.prefix(Self.textLimit))
        entries[tabID] = Entry(url: url, lowered: clipped.lowercased(), text: clipped)
        revision += 1
    }

    func forget(_ tabID: UUID) {
        entries[tabID] = nil
    }
}

/// One tab that matches what you typed.
struct TabMatch: Identifiable {
    let tab: BrowserTab
    let score: Int
    /// A few words around the match on the page, when the page text matched.
    let snippet: String?
    var id: UUID { tab.id }
}

@MainActor
enum TabSearch {
    /// Open tabs matching every typed word, in the title, address or page
    /// text. Title matches rank first, then addresses, then page text.
    static func matches(_ query: String, in store: BrowserStore, limit: Int = 50) -> [TabMatch] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else {
            return store.tabs.map { TabMatch(tab: $0, score: 0, snippet: nil) }
        }
        var results: [TabMatch] = []
        for tab in store.tabs {
            let title = tab.title.lowercased()
            let address = tab.url?.absoluteString.lowercased() ?? ""
            let page = pageText(for: tab, in: store)
            var score = 0
            var contentWord: String?
            var allFound = true
            for word in words {
                if title.contains(word) {
                    score += title.hasPrefix(word) || title.contains(" " + word) ? 30 : 20
                } else if address.contains(word) {
                    score += 12
                } else if let page, page.lowered.contains(word) {
                    score += 4
                    if contentWord == nil { contentWord = word }
                } else {
                    allFound = false
                    break
                }
            }
            guard allFound else { continue }
            if tab.id == store.selectedTabID { score -= 1 } // others first, if equal
            let snippet = contentWord.flatMap { word in page.map { snippetText(in: $0, around: word) } }
            results.append(TabMatch(tab: tab, score: score, snippet: snippet))
        }
        return Array(results.sorted { $0.score > $1.score }.prefix(limit))
    }

    /// The tab's indexed text, or (for tabs restored asleep, which haven't
    /// loaded yet) what "Find a page I've seen" remembers about the address.
    private static func pageText(for tab: BrowserTab, in store: BrowserStore) -> TabIndex.Entry? {
        if let entry = store.tabIndex.entries[tab.id], entry.url == tab.url { return entry }
        guard !tab.isPrivate, let url = tab.url,
              let remembered = store.pageMemory.pages.first(where: { $0.url == url }) else { return nil }
        return TabIndex.Entry(url: url, lowered: remembered.text.lowercased(), text: remembered.text)
    }

    /// "…the words around **your search** on the page…"
    static func snippetText(in entry: TabIndex.Entry, around word: String) -> String {
        guard let range = entry.lowered.range(of: word) else { return "" }
        let offset = entry.lowered.distance(from: entry.lowered.startIndex, to: range.lowerBound)
        let text = entry.text
        // Lowercasing almost never changes length; be safe if it did.
        guard offset < text.count else { return String(text.prefix(140)) }
        let start = text.index(text.startIndex, offsetBy: max(0, offset - 60))
        let end = text.index(start, offsetBy: min(160, text.distance(from: start, to: text.endIndex)))
        var snippet = String(text[start..<end]).trimmingCharacters(in: .whitespaces)
        if start != text.startIndex { snippet = "…" + snippet }
        if end != text.endIndex { snippet += "…" }
        return snippet
    }
}

extension BrowserStore {
    /// After a page loads: reads its words once and hands them to tab
    /// search, Page Memory (PageMemory.swift) and the Translate button
    /// (PageTools.swift).
    func readPageText(of tab: BrowserTab) {
        guard let url = tab.url, ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") else { return }
        Task {
            let script = """
            const text = (document.body ? document.body.innerText : '').slice(0, \(TabIndex.textLimit * 2));
            return [document.querySelector('input[type=password]') ? '1' : '', document.documentElement.lang || '', document.title || '', text];
            """
            guard let parts = try? await tab.runScript(script, arguments: [:]) as? [String], parts.count == 4,
                  tab.url == url else { return }
            let hasPassword = !parts[0].isEmpty
            let text = parts[3]
            if !hasPassword {
                tabIndex.store(text, url: url, for: tab.id)
                rememberPage(in: tab, url: url, text: String(text.prefix(12_000)))
            }
            await tab.detectLanguage(declared: parts[1], sample: parts[2] + " " + String(text.prefix(1_500)))
        }
    }
}

// MARK: - The tab search window (⌥⌘F)

/// A floating search box listing your open tabs; type to narrow them down
/// by title, address or the words on the page.
struct TabSearchView: View {
    @Environment(BrowserStore.self) private var store
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var isFocused: Bool

    var body: some View {
        // Reading the revision makes results refresh as pages finish loading.
        let _ = store.tabIndex.revision
        let results = TabSearch.matches(query, in: store)

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "rectangle.and.text.magnifyingglass")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Nightglass.accent)
                TextField("Search open tabs by title, address or page text", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .foregroundStyle(Nightglass.text)
                    .focused($isFocused)
                    .onSubmit { open(results, at: selected) }
                    .onKeyPress(.downArrow) {
                        selected = min(selected + 1, max(results.count - 1, 0))
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        selected = max(selected - 1, 0)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        close()
                        return .handled
                    }
                Text("\(results.count) of \(store.tabs.count)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Nightglass.mutedText)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 16)
            .frame(height: 52)

            Rectangle().fill(Nightglass.stroke).frame(height: 1)
            if results.isEmpty {
                Text("No open tab mentions “\(query)”.")
                    .font(.system(size: 13))
                    .foregroundStyle(Nightglass.mutedText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, match in
                                TabSearchRow(match: match, query: query, isSelected: index == selected,
                                             isCurrent: match.tab.id == store.selectedTabID)
                                    .id(match.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture { open(results, at: index) }
                                    .onHover { if $0 { selected = index } }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 420)
                    .onChange(of: selected) {
                        if results.indices.contains(selected) { proxy.scrollTo(results[selected].id) }
                    }
                }
            }
            HStack(spacing: 14) {
                Label("Searches page text on this Mac only", systemImage: "lock")
                Spacer()
                Text("↑↓ to pick · Return to switch · Esc to close")
            }
            .font(.system(size: 10.5))
            .foregroundStyle(Nightglass.mutedText)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(width: 640)
        .glassPanel(cornerRadius: 16)
        .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
        .onChange(of: query) { selected = 0 }
        .onAppear {
            query = ""
            selected = 0
            DispatchQueue.main.async { isFocused = true }
        }
    }

    private func open(_ results: [TabMatch], at index: Int) {
        guard results.indices.contains(index) else { return }
        let tab = results[index].tab
        close()
        if let group = store.group(for: tab), group.isCollapsed { store.toggleCollapsed(group) }
        store.select(tab)
    }

    private func close() {
        store.isTabSearchVisible = false
    }
}

private struct TabSearchRow: View {
    let match: TabMatch
    let query: String
    let isSelected: Bool
    let isCurrent: Bool

    var body: some View {
        let tab = match.tab
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let url = tab.url {
                    FaviconView(url: url, size: 16)
                } else {
                    Image(systemName: "square.dashed").foregroundStyle(Nightglass.mutedText)
                }
            }
            .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(highlighted(tab.title))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Nightglass.text)
                        .lineLimit(1)
                    if tab.isPrivate { tag("Private") }
                    if tab.isAsleep { tag("Asleep") }
                    if isCurrent { tag("This tab") }
                }
                Text(tab.url.map { $0.host() ?? $0.absoluteString } ?? "New Tab")
                    .font(.system(size: 11))
                    .foregroundStyle(Nightglass.mutedText)
                    .lineLimit(1)
                if let snippet = match.snippet, !snippet.isEmpty {
                    Text(highlighted(snippet))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Nightglass.secondaryText)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Nightglass.accent.opacity(0.22) : Color.clear)
        )
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(Nightglass.mutedText)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.white.opacity(0.08)))
    }

    /// Makes the typed words stand out in the accent color.
    private func highlighted(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for word in query.split(whereSeparator: \.isWhitespace) {
            var start = result.startIndex
            while start < result.endIndex,
                  let range = result[start..<result.endIndex].range(of: word, options: .caseInsensitive) {
                result[range].foregroundColor = Nightglass.accent
                result[range].inlinePresentationIntent = .stronglyEmphasized
                start = range.upperBound
            }
        }
        return result
    }
}
