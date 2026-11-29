import AppKit
import SwiftUI

/// Handoff between Vela and your iPhone or iPad.
///
/// - **Mac to iPhone:** Vela tells your other devices which page you're on.
///   On the iPhone, it shows at the bottom of the app switcher (or in the
///   Dock on an iPad) as "Safari from Mac": tap it to keep reading there.
/// - **iPhone to Mac:** with Vela as your default browser, the Handoff icon
///   that appears in the Dock when you're reading in Safari on your phone
///   opens that page in Vela.
///
/// Needs the same Apple Account on both devices, Bluetooth and Wi-Fi on, and
/// Handoff turned on (System Settings ▸ General ▸ AirDrop & Handoff on the
/// Mac; Settings ▸ General ▸ AirPlay & Continuity on the iPhone).
/// Private tabs are never handed off. Turn it off in Settings ▸ General.
@MainActor
final class Handoff {
    static let shared = Handoff()

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "vela.handoff") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "vela.handoff")
            if !newValue { shared.stop() }
        }
    }

    private var activity: NSUserActivity?

    /// Called when you switch tabs and when a page finishes loading.
    func update(for tab: BrowserTab?) {
        guard Self.isEnabled, let tab, !tab.isPrivate, let url = tab.url,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            stop()
            return
        }
        if activity == nil {
            let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
            activity.isEligibleForHandoff = true
            activity.isEligibleForSearch = false
            activity.isEligibleForPublicIndexing = false
            self.activity = activity
        }
        guard let activity else { return }
        if activity.webpageURL != url || activity.title != tab.title {
            activity.webpageURL = url
            activity.title = tab.title
            activity.needsSave = true
        }
        activity.becomeCurrent()
    }

    func stop() {
        activity?.invalidate()
        activity = nil
    }

    /// A page handed over from Safari on your iPhone or iPad.
    static func canContinue(_ type: String) -> Bool { type == NSUserActivityTypeBrowsingWeb }

    static func continueActivity(_ activity: NSUserActivity, in store: BrowserStore) -> Bool {
        guard activity.activityType == NSUserActivityTypeBrowsingWeb, let url = activity.webpageURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        if let tab = store.selectedTab, tab.url == nil, tab.mediaSearch == nil {
            tab.load(url)
        } else {
            _ = store.newTab(url: url)
        }
        NSApp.activate()
        return true
    }
}

/// Settings ▸ General.
struct HandoffSetting: View {
    @Environment(BrowserStore.self) private var store
    @State private var isOn = Handoff.isEnabled

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { isOn }, set: {
                isOn = $0
                Handoff.isEnabled = $0
                if $0 { Handoff.shared.update(for: store.selectedTab) }
            })) {
                Text("Hand off pages to my iPhone and iPad")
                Text("The page you're on shows in your iPhone's app switcher, ready to open in Safari. Pages from Safari on your iPhone open in Vela from the Dock. Private tabs are never handed off.")
            }
        } header: {
            Text("Handoff")
        } footer: {
            Text("Both devices need the same Apple Account, with Bluetooth, Wi-Fi and Handoff turned on.")
        }
        .toggleStyle(.switch)
        .tint(Nightglass.accent)
    }
}
