import SwiftUI

/// Sheets for the November 29 features (Site Boosts and the rest). Kept in
/// one place, hung off `ExtraSheets`, so each feature only adds a line here.
struct NewFeatureSheets: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .sheet(item: Binding(
                get: { SiteBoosts.shared.editingSite.map(SheetSite.init) },
                set: { SiteBoosts.shared.editingSite = $0?.id }
            )) { item in
                SiteBoostSheet(site: item.id).environment(store)
            }
            .background {
                Color.clear.sheet(isPresented: Binding(
                    get: { DownloadHistory.shared.isHubVisible },
                    set: { DownloadHistory.shared.isHubVisible = $0 }
                )) {
                    DownloadsHubView()
                }
            }
            .background {
                Color.clear.sheet(isPresented: Binding(
                    get: { FollowedSites.shared.isSheetVisible },
                    set: { FollowedSites.shared.isSheetVisible = $0 }
                )) {
                    FollowingView().environment(store)
                }
            }
            .background {
                Color.clear.sheet(isPresented: Binding(
                    get: { PriceTracker.shared.isSheetVisible },
                    set: { PriceTracker.shared.isSheetVisible = $0 }
                )) {
                    PriceTrackerView().environment(store)
                }
            }
    }
}

/// Lets `.sheet(item:)` take a site name.
struct SheetSite: Identifiable {
    let id: String
}
