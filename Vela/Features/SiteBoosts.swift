import Foundation
import Observation
import SwiftUI
import WebKit

/// Site Boosts: change how one website looks, and Vela remembers it.
///
/// A boost can swap the site's font, make its text bigger or smaller, recolor
/// its background and text, hide parts of the page you never want to see
/// (pick them with the mouse), and add your own CSS. View ▸ Boost This Site…
/// (⌃⌘B) opens the editor.
///
/// **Safety:** a boost is only CSS (styling). It can't run code on the page,
/// read what's on it or send anything anywhere. Boosts aren't made from
/// private tabs, so they never record a site you visited privately.
struct SiteBoost: Codable, Equatable {
    var site: String
    var isOn = true
    /// nil = the site's own font.
    var font: BoostFont?
    /// 1 = normal size.
    var textScale: Double?
    var backgroundColor: UInt32?
    var textColor: UInt32?
    /// CSS selectors of things you hid with "Pick Something to Hide".
    var hidden: [String] = []
    /// Your own CSS, added last.
    var customCSS = ""

    init(site: String) { self.site = site }

    /// The boost as one stylesheet.
    var css: String {
        guard isOn else { return "" }
        var rules: [String] = []
        if let font {
            // Leaves icon fonts and code alone, so icons don't turn into letters.
            rules.append("""
            body, body *:not(i):not(code):not(pre):not(kbd):not(samp):not([class*="icon"]):not([class*="Icon"]):not([class*="material"]) \
            { font-family: \(font.cssStack) !important; }
            """)
        }
        if let textScale, abs(textScale - 1) > 0.01 {
            rules.append("html { zoom: \(String(format: "%.2f", textScale)) !important; }")
        }
        if let backgroundColor {
            rules.append("html, body { background: \(Self.hex(backgroundColor)) !important; }")
        }
        if let textColor {
            rules.append("body, body p, body li, body span, body h1, body h2, body h3, body h4, body td { color: \(Self.hex(textColor)) !important; }")
        }
        if !hidden.isEmpty {
            rules.append(hidden.joined(separator: ",\n") + " { display: none !important; }")
        }
        if !customCSS.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rules.append(customCSS)
        }
        return rules.joined(separator: "\n")
    }

    var isEmpty: Bool {
        font == nil && (textScale ?? 1) == 1 && backgroundColor == nil && textColor == nil
            && hidden.isEmpty && customCSS.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func hex(_ value: UInt32) -> String { String(format: "#%06X", value) }
}

enum BoostFont: String, Codable, CaseIterable, Identifiable {
    case system, rounded, serif, mono, readable
    var id: String { rawValue }

    var name: String {
        switch self {
        case .system: "San Francisco"
        case .rounded: "Rounded"
        case .serif: "New York (serif)"
        case .mono: "Monospaced"
        case .readable: "Georgia"
        }
    }

    var cssStack: String {
        switch self {
        case .system: "-apple-system, system-ui, sans-serif"
        case .rounded: "ui-rounded, -apple-system, sans-serif"
        case .serif: "ui-serif, 'New York', Georgia, serif"
        case .mono: "ui-monospace, 'SF Mono', Menlo, monospace"
        case .readable: "Georgia, 'Times New Roman', serif"
        }
    }
}

@MainActor
@Observable
final class SiteBoosts {
    static let shared = SiteBoosts()

    /// Every boost, by site name ("youtube.com").
    private(set) var boosts: [String: SiteBoost] = [:]
    /// The site whose boost editor is open.
    var editingSite: String?

    private static let key = "vela.siteBoosts"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([String: SiteBoost].self, from: data) {
            boosts = saved
        }
    }

    func boost(for site: String) -> SiteBoost { boosts[site] ?? SiteBoost(site: site) }


    func save(_ boost: SiteBoost) {
        if boost.isEmpty { boosts[boost.site] = nil } else { boosts[boost.site] = boost }
        persist()
    }

    func remove(_ site: String) {
        boosts[site] = nil
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(boosts) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    /// The page script: puts the matching boost's stylesheet on each page,
    /// and lets Vela swap it live while you edit.
    func script() -> WKUserScript {
        var sheets: [String: String] = [:]
        for (site, boost) in boosts where boost.isOn { sheets[site] = boost.css }
        let json = (try? JSONEncoder().encode(sheets)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let source = """
        (() => {
          if (window.__velaBoost) return;
          const sheets = \(json);
          const host = location.hostname.toLowerCase().replace(/^www\\./, '');
          let mine = sheets[host];
          if (mine === undefined) {
            for (const site of Object.keys(sheets)) {
              if (host.endsWith('.' + site)) { mine = sheets[site]; break; }
            }
          }
          const style = document.createElement('style');
          style.id = 'vela-boost';
          const attach = () => {
            if (!style.textContent) { style.remove(); return; }
            const parent = document.head || document.documentElement;
            if (style.parentNode !== parent || parent.lastElementChild !== style) parent.appendChild(style);
          };
          const apply = (css) => { style.textContent = css || ''; attach(); };
          window.__velaBoost = { apply };
          if (mine) {
            apply(mine);
            // Sites that add their own styles later would win; keep ours last.
            document.addEventListener('DOMContentLoaded', attach);
            window.addEventListener('load', attach);
          }
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    }

    /// Lets you click the part of the page to hide. Returns a CSS selector
    /// for it, or nil if you pressed Esc.
    static let pickScript = """
    return await new Promise((resolve) => {
      const box = document.createElement('div');
      box.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;border:2px solid #8B7CFF;' +
        'background:rgba(139,124,255,0.18);border-radius:4px;transition:all 60ms ease-out;display:none';
      const tip = document.createElement('div');
      tip.textContent = 'Click what to hide · Esc to cancel';
      tip.style.cssText = 'position:fixed;z-index:2147483647;top:12px;left:50%;transform:translateX(-50%);' +
        'background:#14151c;color:#fff;font:13px -apple-system,sans-serif;padding:8px 14px;border-radius:999px;' +
        'box-shadow:0 4px 20px rgba(0,0,0,.4);pointer-events:none';
      document.documentElement.append(box, tip);
      let current = null;
      const describe = (el) => {
        const cssEscape = (s) => (window.CSS && CSS.escape) ? CSS.escape(s) : s.replace(/[^a-zA-Z0-9_-]/g, '\\\\$&');
        if (el.id && !/\\d{3,}/.test(el.id) && document.querySelectorAll('#' + cssEscape(el.id)).length === 1) {
          return '#' + cssEscape(el.id);
        }
        const parts = [];
        let node = el;
        while (node && node.nodeType === 1 && node !== document.body && parts.length < 5) {
          let part = node.tagName.toLowerCase();
          if (node.id && !/\\d{3,}/.test(node.id)) { parts.unshift('#' + cssEscape(node.id) + ' > ' + part); break; }
          const classes = [...node.classList].filter((c) => !/\\d{3,}|hover|active|focus|open|selected/.test(c)).slice(0, 2);
          if (classes.length) part += '.' + classes.map(cssEscape).join('.');
          const parent = node.parentElement;
          if (parent) {
            const same = [...parent.children].filter((c) => c.tagName === node.tagName);
            if (same.length > 1 && !classes.length) part += ':nth-of-type(' + (same.indexOf(node) + 1) + ')';
          }
          parts.unshift(part);
          const selector = parts.join(' > ');
          try { if (document.querySelectorAll(selector).length === 1) return selector; } catch (e) {}
          node = parent;
        }
        return parts.join(' > ');
      };
      const move = (event) => {
        const el = document.elementFromPoint(event.clientX, event.clientY);
        if (!el || el === document.documentElement || el === document.body) { box.style.display = 'none'; current = null; return; }
        current = el;
        const r = el.getBoundingClientRect();
        Object.assign(box.style, { display: 'block', top: r.top + 'px', left: r.left + 'px', width: r.width + 'px', height: r.height + 'px' });
      };
      const finish = (value) => {
        document.removeEventListener('mousemove', move, true);
        document.removeEventListener('click', click, true);
        document.removeEventListener('keydown', key, true);
        box.remove(); tip.remove();
        resolve(value);
      };
      const click = (event) => {
        event.preventDefault(); event.stopPropagation();
        finish(current ? describe(current) : null);
      };
      const key = (event) => { if (event.key === 'Escape') { event.preventDefault(); finish(null); } };
      document.addEventListener('mousemove', move, true);
      document.addEventListener('click', click, true);
      document.addEventListener('keydown', key, true);
    });
    """
}

extension BrowserStore {
    /// View ▸ Boost This Site…
    func editBoostForCurrentSite() {
        guard let tab = selectedTab, !tab.isPrivate, let url = tab.url,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            showNotice("Open a website first. Boosts can't be made in private tabs.")
            return
        }
        SiteBoosts.shared.editingSite = BrowserStore.siteName(url)
    }

    /// Saves a boost and restyles every open tab on that site right away.
    func applyBoost(_ boost: SiteBoost) {
        SiteBoosts.shared.save(boost)
        let css = boost.css
        // Open pages restyle right away. The script new pages get is rebuilt
        // once you stop changing things, not on every slider step for every tab.
        boostScriptsTask?.cancel()
        boostScriptsTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            for tab in self.tabs { tab.installScripts(for: self.privacy) }
        }
        for tab in tabs {
            guard let url = tab.url, !tab.isAsleep else { continue }
            let site = BrowserStore.siteName(url)
            guard site == boost.site || site.hasSuffix("." + boost.site) else { continue }
            tab.webView.callAsyncJavaScript(
                "if (window.__velaBoost) window.__velaBoost.apply(css);",
                arguments: ["css": css], in: nil, in: .defaultClient
            ) { _ in }
        }
    }

    /// "Pick Something to Hide": closes the editor, lets you click a part of
    /// the page, then reopens the editor with it hidden.
    func pickElementToHide(for site: String) {
        guard let tab = selectedTab else { return }
        SiteBoosts.shared.editingSite = nil
        Task { @MainActor in
            let value = try? await tab.webView.callAsyncJavaScript(
                SiteBoosts.pickScript, arguments: [:], in: nil, contentWorld: .defaultClient)
            var boost = SiteBoosts.shared.boost(for: site)
            if let selector = value as? String, !selector.isEmpty, selector.count < 400,
               !boost.hidden.contains(selector) {
                boost.hidden.append(selector)
                applyBoost(boost)
            }
            SiteBoosts.shared.editingSite = site
        }
    }
}

/// The boost editor.
struct SiteBoostSheet: View {
    @Environment(BrowserStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let site: String
    @State private var boost: SiteBoost

    init(site: String) {
        self.site = site
        _boost = State(initialValue: SiteBoosts.shared.boost(for: site))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Boost \(site)", systemImage: "wand.and.stars")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Toggle("On", isOn: $boost.isOn)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .help("Turn this boost on or off")
            }
            .padding(16)

            Form {
                Section("Text") {
                    Picker("Font", selection: $boost.font) {
                        Text("The site's own").tag(BoostFont?.none)
                        ForEach(BoostFont.allCases) { font in
                            Text(font.name).tag(BoostFont?.some(font))
                        }
                    }
                    LabeledContent("Size") {
                        HStack {
                            Slider(value: Binding(get: { boost.textScale ?? 1 },
                                                  set: { boost.textScale = abs($0 - 1) < 0.02 ? nil : $0 }),
                                   in: 0.7...1.6)
                            Text("\(Int(((boost.textScale ?? 1) * 100).rounded()))%")
                                .monospacedDigit()
                                .frame(width: 44, alignment: .trailing)
                        }
                        .frame(width: 240)
                    }
                }

                Section("Colors") {
                    OptionalColorRow(title: "Background", value: $boost.backgroundColor, fallback: 0x14151C)
                    OptionalColorRow(title: "Text", value: $boost.textColor, fallback: 0xEDEEF2)
                }

                Section {
                    ForEach(boost.hidden, id: \.self) { selector in
                        HStack {
                            Text(selector)
                                .font(.system(size: 11, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                boost.hidden.removeAll { $0 == selector }
                            } label: { Image(systemName: "eye") }
                                .buttonStyle(.borderless)
                                .help("Show it again")
                        }
                    }
                    Button {
                        store.applyBoost(boost)
                        store.pickElementToHide(for: site)
                    } label: {
                        Label("Pick Something to Hide…", systemImage: "cursorarrow.rays")
                    }
                } header: {
                    Text("Hidden parts")
                } footer: {
                    Text("Click a banner, sidebar or anything else on the page and it stays hidden every time.")
                }

                Section("Your own CSS") {
                    TextEditor(text: $boost.customCSS)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 90)
                }
            }
            .formStyle(.grouped)

            HStack {
                if SiteBoosts.shared.boosts[site] != nil {
                    Button("Remove Boost", role: .destructive) {
                        store.applyBoost(SiteBoost(site: site))
                        dismiss()
                    }
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 520, height: 600)
        .tint(Nightglass.accent)
        // Every change shows on the page right away.
        .onChange(of: boost) { _, new in store.applyBoost(new) }
    }
}

/// A color you can switch on and pick, or leave as the site's own.
private struct OptionalColorRow: View {
    let title: String
    @Binding var value: UInt32?
    let fallback: UInt32

    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { value != nil }, set: { value = $0 ? fallback : nil }))
            Spacer()
            if value != nil {
                ColorPicker("", selection: Binding(
                    get: { Color(hex: value ?? fallback) },
                    set: { value = $0.hexValue }
                ), supportsOpacity: false)
                .labelsHidden()
            }
        }
    }
}

/// Settings ▸ Appearance: every site you boosted.
struct SiteBoostsSettingsSection: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        let boosts = SiteBoosts.shared.boosts.values.sorted { $0.site < $1.site }
        Section {
            if boosts.isEmpty {
                Text("No boosts yet. Open a site and choose View ▸ Boost This Site… (⌃⌘B).")
                    .foregroundStyle(.secondary)
            }
            ForEach(boosts, id: \.site) { boost in
                HStack {
                    Toggle(boost.site, isOn: Binding(get: { boost.isOn }, set: {
                        var changed = boost
                        changed.isOn = $0
                        store.applyBoost(changed)
                    }))
                    Button("Edit") { SiteBoosts.shared.editingSite = boost.site }
                    Button {
                        store.applyBoost(SiteBoost(site: boost.site))
                    } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Remove this boost")
                }
            }
        } header: {
            Text("Site Boosts")
        } footer: {
            Text("Boosts change only how a site looks: fonts, colors, size and hidden parts.")
        }
    }
}
