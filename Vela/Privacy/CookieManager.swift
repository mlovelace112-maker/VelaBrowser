import Foundation
import Observation
import WebKit

/// One website's stored cookies and data, as listed in the cookie manager.
/// A website can have data in your normal tabs and in containers; the
/// list shows it once, and deleting it deletes it everywhere.
struct SiteData: Identifiable {
    var id: String { name }
    let name: String
    /// The website's data in each place it's stored.
    let records: [(store: WKWebsiteDataStore, record: WKWebsiteDataRecord)]
    let cookieCount: Int
    let isTracker: Bool
}

/// Lists and deletes the cookies and site data that websites store in Vela.
///
/// WebKit keeps this data in "website data stores": one for normal tabs and
/// one per container (Personal, Work…). We ask each for a list of sites
/// (data records) and cookies, then delete records when you ask.
/// Private tabs use separate in-memory stores, so they never show up here.
@MainActor
@Observable
final class CookieManager {
    private(set) var sites: [SiteData] = []
    private(set) var isLoading = false

    /// The containers' stores (set by BrowserStore), so their cookies are
    /// listed and cleared too.
    @ObservationIgnored var containerStores: () -> [WKWebsiteDataStore] = { [] }

    private var allStores: [WKWebsiteDataStore] { [WKWebsiteDataStore.default()] + containerStores() }

    func reload() async {
        isLoading = true
        var byName: [String: [(store: WKWebsiteDataStore, record: WKWebsiteDataRecord)]] = [:]
        var cookies: [HTTPCookie] = []
        for store in allStores {
            for record in await Self.fetchRecords(in: store) {
                byName[record.displayName, default: []].append((store, record))
            }
            cookies += await Self.fetchCookies(in: store)
        }
        sites = byName
            .map { name, records in
                SiteData(
                    name: name,
                    records: records,
                    cookieCount: cookies.filter { Self.cookie($0, belongsTo: name) }.count,
                    isTracker: ContentBlocker.isTracker(name)
                )
            }
            // Trackers first, then the sites with the most cookies.
            .sorted { lhs, rhs in
                if lhs.isTracker != rhs.isTracker { return lhs.isTracker }
                if lhs.cookieCount != rhs.cookieCount { return lhs.cookieCount > rhs.cookieCount }
                return lhs.name < rhs.name
            }
        isLoading = false
    }

    func delete(_ site: SiteData) async {
        await Self.remove(site.records)
        await reload()
    }

    func deleteTrackers() async {
        await Self.remove(sites.filter(\.isTracker).flatMap(\.records))
        await reload()
    }

    /// Deletes every site's data except the kept ones, in normal tabs and
    /// every container (used by "Clear cookies when I quit").
    func deleteAll(keeping kept: Set<String>, thenReload: Bool = true) async {
        for store in allStores {
            let records = await Self.fetchRecords(in: store).filter { record in
                !kept.contains { record.displayName == $0 || record.displayName.hasSuffix("." + $0) }
            }
            await Self.remove(records.map { (store, $0) })
        }
        if thenReload { await reload() }
    }

    // MARK: - WebKit calls, wrapped so we can `await` them

    private static func fetchRecords(in store: WKWebsiteDataStore) async -> [WKWebsiteDataRecord] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[WKWebsiteDataRecord], Never>) in
            store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
                continuation.resume(returning: records)
            }
        }
    }

    private static func fetchCookies(in store: WKWebsiteDataStore) async -> [HTTPCookie] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
            store.httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    private static func remove(_ records: [(store: WKWebsiteDataStore, record: WKWebsiteDataRecord)]) async {
        // Each store deletes its own records.
        var byStore: [ObjectIdentifier: (store: WKWebsiteDataStore, records: [WKWebsiteDataRecord])] = [:]
        for (store, record) in records {
            byStore[ObjectIdentifier(store), default: (store, [])].records.append(record)
        }
        for (store, storeRecords) in byStore.values {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: storeRecords) {
                    continuation.resume()
                }
            }
        }
    }

    static func cookie(_ cookie: HTTPCookie, belongsTo site: String) -> Bool {
        var domain = cookie.domain.lowercased()
        if domain.hasPrefix(".") { domain.removeFirst() }
        return domain == site || domain.hasSuffix("." + site)
    }
}
