import AppKit
import UserNotifications

/// Handles app-wide events from macOS: launching and quitting.
///
/// It also owns the `BrowserStore`, so that when you quit, Vela can still
/// reach your settings and clear cookies before it closes.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store: BrowserStore = {
        // Must run before the store loads your bookmarks and settings.
        SandboxMigration.runIfNeeded()
        return BrowserStore()
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Watch battery, Low Power Mode and window visibility (Energy.swift).
        Energy.shared.start()
        // Set the Dock icon directly from the asset catalog. macOS caches app
        // icons aggressively, so this makes the Vela icon appear right away.
        if let icon = NSImage(named: "VelaIcon") {
            NSApp.applicationIconImage = icon
        }
        // Downloads hub clean-up (off unless you pick a number of days), now and daily.
        DownloadHistory.shared.cleanUp()
        let cleanUp = Timer.scheduledTimer(withTimeInterval: 86_400, repeats: true) { _ in
            Task { @MainActor in DownloadHistory.shared.cleanUp() }
        }
        // Lets macOS run it alongside other wake-ups instead of waking the Mac just for this.
        cleanUp.tolerance = 3_600
        // New posts on sites you follow, and prices you track.
        FollowedSites.shared.startChecking()
        PriceTracker.shared.startChecking(store: store)
        // Start looking for new versions of Vela (see Updater.swift).
        Updater.shared.start()
        // Clicking a watched-page notification opens that page.
        UNUserNotificationCenter.current().delegate = self
        // Remind about waiting macOS security updates (WebKit gets its fixes there).
        Task { @MainActor in
            if let update = await Updater.shared.checkMacOSUpdates() {
                self.store.showNotice("macOS update available: \(update). It includes web security fixes.")
            }
        }
    }

    /// Links and web pages opened from other apps (when Vela is your default
    /// browser), Finder, or Dock drops.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { store.openExternal(url) }
        NSApp.activate()
    }

    /// Handoff: a page you were reading in Safari on your iPhone or iPad.
    func application(_ application: NSApplication, willContinueUserActivityWithType userActivityType: String) -> Bool {
        Handoff.canContinue(userActivityType)
    }

    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        Handoff.continueActivity(userActivity, in: store)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Pick up bookmarks you changed in Safari while Vela was in the background.
        store.safariBookmarks.reload()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Remember your tabs for next time (Settings ▸ General ▸ Tabs).
        store.saveSession()
        store.saveHistory()
        store.activity.save()
        store.play.save()
        store.pageMemory.save()
        guard store.privacy.clearCookiesOnQuit else { return .terminateNow }

        // Clearing data takes a moment, so ask macOS to wait ("terminate later"),
        // delete everything except kept sites, then say "OK, quit now".
        let kept = store.privacy.keptSites
        Task {
            await store.cookieManager.deleteAll(keeping: kept, thenReload: false)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let address = response.notification.request.content.userInfo["url"] as? String
        Task { @MainActor in
            if let address, let url = URL(string: address) {
                self.store.open(url, inNewTab: true)
                NSApp.activate()
            }
            completionHandler()
        }
    }

    /// Show watched-page news even while Vela is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
