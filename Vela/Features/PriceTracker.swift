import Charts
import Foundation
import Observation
import SwiftUI
import UserNotifications
import WebKit

/// Price tracker: View ▸ Track This Price on a product page. Vela checks the
/// price every 6 hours, draws its history, and sends a notification when it
/// drops to a new low or below the price you set.
///
/// The price is read from the page's own product data (what shops publish
/// for Google Shopping), so it needs no Claude and no account. Pages are
/// checked in the same container you tracked them from (Shopping, say).
struct TrackedProduct: Identifiable, Codable, Equatable {
    struct Point: Codable, Equatable {
        var date: Date
        var price: Double
    }

    var id = UUID()
    var url: URL
    var title: String
    var currency: String?
    var containerID: UUID?
    var history: [Point] = []
    /// Tell me when it's at or below this.
    var targetPrice: Double?
    var lastChecked: Date?
    var lastError: String?

    var current: Double? { history.last?.price }
    var lowest: Double? { history.map(\.price).min() }
    var highest: Double? { history.map(\.price).max() }

    func format(_ price: Double) -> String {
        price.formatted(.currency(code: currency ?? Locale.current.currency?.identifier ?? "USD"))
    }
}

@MainActor
@Observable
final class PriceTracker {
    static let shared = PriceTracker()

    private(set) var products: [TrackedProduct] = []
    var isSheetVisible = false

    private static var fileURL: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("price-tracker.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let saved = try? JSONDecoder().decode([TrackedProduct].self, from: data) {
            products = saved
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(products) { try? data.write(to: Self.fileURL, options: .atomic) }
    }


    func add(_ product: TrackedProduct) {
        products.removeAll { $0.url == product.url }
        products.insert(product, at: 0)
        save()
    }

    func remove(_ product: TrackedProduct) {
        products.removeAll { $0.id == product.id }
        save()
    }

    func setTarget(_ price: Double?, for id: UUID) {
        guard let index = products.firstIndex(where: { $0.id == id }) else { return }
        products[index].targetPrice = price
        save()
    }

    // MARK: Reading prices

    /// Finds the product's price in the page's structured data (JSON-LD,
    /// meta tags, microdata), with Amazon's price box as a fallback.
    static let priceScript = """
    const out = { price: null, currency: null, title: null };
    const num = (v) => {
      if (v === null || v === undefined) return null;
      let s = String(v).replace(/[^0-9.,]/g, '');
      if (/,\\d{2}$/.test(s) && !/\\.\\d{2}$/.test(s)) s = s.replace(/\\./g, '').replace(',', '.');
      else s = s.replace(/,/g, '');
      const n = parseFloat(s);
      return isFinite(n) && n > 0 ? n : null;
    };
    const fromOffers = (offers) => {
      if (!offers) return null;
      const list = Array.isArray(offers) ? offers : [offers];
      for (const o of list) {
        const p = num(o.price ?? o.lowPrice ?? (o.priceSpecification && [].concat(o.priceSpecification)[0].price));
        if (p) return { price: p, currency: o.priceCurrency || (o.priceSpecification && [].concat(o.priceSpecification)[0].priceCurrency) || null };
      }
      return null;
    };
    for (const s of document.querySelectorAll('script[type="application/ld+json"]')) {
      let data;
      try { data = JSON.parse(s.textContent); } catch (e) { continue; }
      const queue = [].concat(data);
      while (queue.length) {
        const d = queue.shift();
        if (!d || typeof d !== 'object') continue;
        if (d['@graph']) queue.push(...[].concat(d['@graph']));
        const types = [].concat(d['@type'] || []);
        if (types.includes('Product') || types.includes('ProductGroup')) {
          const found = fromOffers(d.offers);
          if (found) return { ...found, title: d.name || document.title };
        }
      }
    }
    const meta = (n) => {
      const el = document.querySelector(`meta[property="${n}"], meta[name="${n}"], meta[itemprop="${n}"]`);
      return el ? el.getAttribute('content') : null;
    };
    let p = num(meta('product:price:amount') || meta('og:price:amount'));
    if (p) return { price: p, currency: meta('product:price:currency') || meta('og:price:currency'), title: document.title };
    const micro = document.querySelector('[itemprop="price"]');
    if (micro) {
      p = num(micro.getAttribute('content') || micro.textContent);
      const cur = document.querySelector('[itemprop="priceCurrency"]');
      if (p) return { price: p, currency: cur ? (cur.getAttribute('content') || cur.textContent) : null, title: document.title };
    }
    const amazon = document.querySelector('#corePrice_feature_div .a-offscreen, #corePriceDisplay_desktop_feature_div .a-offscreen, .a-price .a-offscreen');
    if (amazon) {
      p = num(amazon.textContent);
      if (p) return { price: p, currency: null, title: (document.getElementById('productTitle') || {}).textContent || document.title };
    }
    return out;
    """

    struct Reading {
        var price: Double
        var currency: String?
        var title: String
    }

    static func reading(from value: Any?) -> Reading? {
        guard let dict = value as? [String: Any], let price = (dict["price"] as? NSNumber)?.doubleValue, price > 0 else { return nil }
        let currency = (dict["currency"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
        let title = ((dict["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Reading(price: price, currency: currency?.count == 3 ? currency : nil, title: title)
    }

    // MARK: Checking prices

    private var timer: Timer?

    func startChecking(store: BrowserStore) {
        guard timer == nil else { return }
        Task { await checkDue(store: store) }
        timer = Timer.scheduledTimer(withTimeInterval: 1_800, repeats: true) { [weak store] _ in
            Task { @MainActor in
                if let store { await PriceTracker.shared.checkDue(store: store) }
            }
        }
        // Lets macOS line this up with other wake-ups (saves battery).
        timer?.tolerance = 300
    }

    func checkDue(store: BrowserStore) async {
        let due = products.filter { ($0.lastChecked ?? .distantPast) < Date().addingTimeInterval(-6 * 3_600) }
        for product in due { await check(product.id, store: store) }
    }

    func check(_ id: UUID, store: BrowserStore) async {
        guard let product = products.first(where: { $0.id == id }) else { return }
        let containerExists = store.containers.contains { $0.id == product.containerID }
        let dataStore = store.configuration(forContainer: containerExists ? product.containerID : nil).websiteDataStore
        let value = await PriceReader.read(product.url, script: Self.priceScript, dataStore: dataStore, rules: store.backgroundRuleLists)
        guard let index = products.firstIndex(where: { $0.id == id }) else { return }
        products[index].lastChecked = Date()
        guard let reading = Self.reading(from: value) else {
            products[index].lastError = "Couldn't find the price last time."
            save()
            return
        }
        products[index].lastError = nil
        let before = products[index]
        products[index].history.append(.init(date: Date(), price: reading.price))
        if products[index].history.count > 500 { products[index].history.removeFirst() }
        save()
        notifyIfWorthIt(before: before, now: products[index])
    }

    private func notifyIfWorthIt(before: TrackedProduct, now: TrackedProduct) {
        guard let price = now.current, let previous = before.current, price < previous - 0.009 else { return }
        var message: String?
        if let target = now.targetPrice, price <= target, previous > target {
            message = "Now \(now.format(price)), at or below your \(now.format(target))."
        } else if let lowest = before.lowest, price < lowest - 0.009 {
            message = "Dropped to \(now.format(price)), the lowest Vela has seen (was \(now.format(previous)))."
        }
        guard let message else { return }
        let content = UNMutableNotificationContent()
        content.title = now.title
        content.body = message
        content.sound = .default
        content.userInfo = ["url": now.url.absoluteString]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "price-\(now.id)-\(Date().timeIntervalSince1970)",
                                                                     content: content, trigger: nil))
    }
}

extension BrowserStore {
    /// View ▸ Track This Price
    func trackCurrentPrice() {
        guard let tab = selectedTab, !tab.isPrivate, let url = tab.url,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            showNotice("Open a product page first. Prices can't be tracked from private tabs.")
            return
        }
        Task {
            let value = try? await tab.runScript(PriceTracker.priceScript, arguments: [:])
            guard let reading = PriceTracker.reading(from: value) else {
                showNotice("Vela couldn't find a price on this page.")
                return
            }
            let title = reading.title.isEmpty ? tab.title : reading.title
            var product = TrackedProduct(url: url, title: String(title.prefix(140)), currency: reading.currency,
                                         containerID: tab.containerID)
            product.history = [.init(date: Date(), price: reading.price)]
            product.lastChecked = Date()
            PriceTracker.shared.add(product)
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            showNotice("Tracking \(product.format(reading.price)). Vela checks every 6 hours (View ▸ Price Tracker).")
        }
    }
}

/// Loads a page out of sight and runs a script on it (for price checks).
@MainActor
final class PriceReader: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var script = ""
    private var continuation: CheckedContinuation<Any?, Never>?

    static func read(_ url: URL, script: String, dataStore: WKWebsiteDataStore, rules: [WKContentRuleList]) async -> Any? {
        let reader = PriceReader()
        reader.script = script
        return await reader.load(url, dataStore: dataStore, rules: rules)
    }

    private func load(_ url: URL, dataStore: WKWebsiteDataStore, rules: [WKContentRuleList]) async -> Any? {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        // The shield and ad blocker, so trackers don't run with your cookies
        // while Vela checks the price in the background.
        for list in rules { configuration.userContentController.add(list) }
        configuration.applicationNameForUserAgent = SafariIdentity.applicationName
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 900), configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        let value: Any? = await withCheckedContinuation { continuation in
            self.continuation = continuation
            webView.load(URLRequest(url: url, timeoutInterval: 30))
            Task {
                try? await Task.sleep(for: .seconds(45))
                self.finish(nil)
            }
        }
        self.webView = nil
        return value
    }

    private func finish(_ value: Any?) {
        continuation?.resume(returning: value)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task {
            try? await Task.sleep(for: .seconds(3))
            let value = try? await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient)
            finish(value)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(nil) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { finish(nil) }
}

// MARK: - Views

struct PriceTrackerView: View {
    @Environment(BrowserStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var isChecking = false

    var body: some View {
        let tracker = PriceTracker.shared
        VStack(spacing: 0) {
            HStack {
                Label("Price Tracker", systemImage: "tag")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button {
                    isChecking = true
                    Task {
                        for product in tracker.products { await tracker.check(product.id, store: store) }
                        isChecking = false
                    }
                } label: {
                    if isChecking { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(isChecking || tracker.products.isEmpty)
                .help("Check all prices now")
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Rectangle().fill(Nightglass.stroke).frame(height: 1)

            if tracker.products.isEmpty {
                ContentUnavailableView("No prices tracked", systemImage: "tag",
                                       description: Text("Open a product page and choose View ▸ Track This Price. Vela checks it every 6 hours and tells you when it drops."))
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(tracker.products) { product in
                            ProductCard(product: product) {
                                store.open(product.url, inNewTab: true)
                                dismiss()
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(width: 640, height: 600)
    }
}

private struct ProductCard: View {
    let product: TrackedProduct
    let open: () -> Void
    @State private var target = ""
    @State private var hovered: TrackedProduct.Point?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Button(action: open) {
                        Text(product.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Nightglass.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    Text(BrowserStore.siteName(product.url))
                        .font(.system(size: 11))
                        .foregroundStyle(Nightglass.mutedText)
                }
                Spacer()
                if let current = product.current {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(product.format(current))
                            .font(.system(size: 20, weight: .semibold, design: .rounded))
                            .foregroundStyle(Nightglass.text)
                        if let lowest = product.lowest, let highest = product.highest, highest > lowest {
                            Text("Low \(product.format(lowest)) · High \(product.format(highest))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Nightglass.mutedText)
                        }
                    }
                }
            }

            if product.history.count > 1 {
                chart
            } else {
                Text("The price history appears after the next check.")
                    .font(.system(size: 11))
                    .foregroundStyle(Nightglass.mutedText)
            }

            HStack(spacing: 8) {
                Text("Tell me below")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Nightglass.secondaryText)
                TextField("price", text: $target)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .onSubmit(saveTarget)
                if let error = product.lastError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11))
                        .foregroundStyle(Nightglass.caution)
                } else if let checked = product.lastChecked {
                    Text("Checked \(checked.formatted(.relative(presentation: .named)))")
                        .font(.system(size: 11))
                        .foregroundStyle(Nightglass.mutedText)
                }
                Spacer()
                Button { PriceTracker.shared.remove(product) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Stop tracking")
            }
        }
        .padding(14)
        .glassPanel()
        .onAppear { target = product.targetPrice.map { String(format: "%.2f", $0) } ?? "" }
        .onDisappear(perform: saveTarget)
    }

    /// The price over time: one thin line, a dashed line at your target price,
    /// and the exact price under the pointer.
    private var chart: some View {
        Chart {
            ForEach(Array(product.history.enumerated()), id: \.offset) { _, point in
                LineMark(x: .value("Date", point.date), y: .value("Price", point.price))
                    .interpolationMethod(.stepEnd)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .foregroundStyle(Nightglass.accent)
            }
            if let target = product.targetPrice {
                RuleMark(y: .value("Target", target))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(Nightglass.mutedText)
            }
            if let hovered {
                PointMark(x: .value("Date", hovered.date), y: .value("Price", hovered.price))
                    .symbolSize(60)
                    .foregroundStyle(Nightglass.accent)
                    .annotation(position: .top, spacing: 4) {
                        Text("\(product.format(hovered.price)) · \(hovered.date.formatted(date: .abbreviated, time: .omitted))")
                            .font(.system(size: 10.5, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.75)))
                            .foregroundStyle(Nightglass.text)
                    }
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    .foregroundStyle(Nightglass.mutedText)
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.06))
                AxisValueLabel {
                    if let price = value.as(Double.self) { Text(product.format(price)) }
                }
                .foregroundStyle(Nightglass.mutedText)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { _ in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let date: Date = proxy.value(atX: location.x) else { return }
                            hovered = product.history.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
                        case .ended:
                            hovered = nil
                        }
                    }
            }
        }
        .frame(height: 110)
    }

    private func saveTarget() {
        let cleaned = target.replacingOccurrences(of: "[^0-9.]", with: "", options: .regularExpression)
        let value = Double(cleaned)
        if value != product.targetPrice { PriceTracker.shared.setTarget(value, for: product.id) }
    }
}
