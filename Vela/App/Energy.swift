import AppKit
import IOKit.ps
import SwiftUI

/// Keeps track of things that decide how much work Vela should do to save
/// battery: whether the Mac is running on battery, whether Low Power Mode is
/// on, whether Vela is the app you're using, and whether any of its windows
/// can be seen at all.
///
/// Views and background jobs ask this before doing something that only
/// looks nice (moving backgrounds, glows, Pip) or that can wait (checking
/// Spotify, counting time on sites). When nobody can see Vela, or you're
/// unplugged, they do less, so macOS can let the Mac's processor rest
/// ("App Nap").
@MainActor
@Observable
final class Energy {
    static let shared = Energy()

    /// The Mac is running on its battery (not plugged in).
    private(set) var onBattery = false
    /// How full the battery is, 0–100 (nil on a Mac without one).
    private(set) var batteryPercent: Int?
    /// macOS Low Power Mode is on (System Settings ▸ Battery).
    private(set) var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    /// Vela is the app in front.
    private(set) var appIsActive = NSApp?.isActive ?? true
    /// At least part of a Vela window is on screen (not minimized, hidden,
    /// or covered by other windows, and the screen isn't asleep or locked).
    private(set) var appIsVisible = true

    @ObservationIgnored private var powerSource: CFRunLoopSource?

    private init() {
        onBattery = Self.readOnBattery()
        batteryPercent = Self.readBatteryPercent()
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Energy.shared.appIsActive = true }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Energy.shared.appIsActive = false }
        }
        center.addObserver(forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Energy.shared.appIsVisible = NSApp.occlusionState.contains(.visible)
            }
        }
        center.addObserver(forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Energy.shared.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
        // macOS tells us when the Mac is plugged in or unplugged.
        if let source = IOPSNotificationCreateRunLoopSource({ _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Energy.shared.onBattery = Energy.readOnBattery()
                    Energy.shared.batteryPercent = Energy.readBatteryPercent()
                }
            }
        }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSource = source
        }
    }

    /// Call once at launch so the notifications above are in place.
    func start() {}

    private static func readOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }

    /// Below this much battery (while unplugged), Lean mode turns on even
    /// when the setting is Off.
    static let lowBatteryPercent = 30

    private static func readBatteryPercent() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return current * 100 / max
        }
        return nil
    }

    /// The battery is low (30% or less) and the Mac is unplugged.
    var batteryIsLow: Bool {
        onBattery && (batteryPercent ?? 100) <= Self.lowBatteryPercent
    }

    /// Lean mode (Settings ▸ Appearance ▸ Lean mode) is on right now: Vela
    /// drops its costly looks to save battery and memory. On while unplugged
    /// by default, or always, and always while macOS Low Power Mode is on or
    /// the battery is at 30% or less.
    ///
    /// What it changes, and what each costs when it's not lean:
    /// - Frosted glass → solid dark color. Live blur makes WindowServer
    ///   redraw what's behind the window whenever anything under it moves.
    /// - Every decorative animation stops (glows, Play chip, backgrounds).
    /// - Pip leaves the toolbar.
    /// - New Tab shows no photo: nothing to download or hold in memory.
    /// - Hovering a tab shows no page picture.
    /// - Tabs you leave alone sleep after 5 minutes.
    /// The first three can be kept with the "Keep" switches in Settings.
    var isLean: Bool {
        if lowPowerMode || batteryIsLow { return true }
        switch Appearance.shared.settings.lean {
        case .off: return false
        case .onBattery: return onBattery
        case .always: return true
        }
    }

    /// Lean and you didn't keep the frosted glass.
    var dropsGlass: Bool { isLean && Appearance.shared.settings.leanKeepsGlass != true }
    /// Lean and you didn't keep Pip.
    var hidesPip: Bool { isLean && Appearance.shared.settings.leanKeepsPip != true }
    /// Lean and you didn't keep the New Tab photo.
    var dropsNewTabPhoto: Bool { isLean && Appearance.shared.settings.leanKeepsNewTabPhoto != true }

    /// No decorative animation at all.
    var savingHard: Bool { isLean }

    /// Whether decorative animations (glows, moving backgrounds, Pip) should
    /// run in a window whose state is `windowState`. Only in the window
    /// you're using, only while it can be seen, and never while saving hard.
    func allowsDecoration(in windowState: ControlActiveState) -> Bool {
        Appearance.shared.settings.animationsEnabled
            && windowState == .key && appIsActive && appIsVisible && !savingHard
    }

    /// How long a tab you've left alone stays awake, in minutes, given your
    /// setting (`chosen`, 0 = never). Lean: 5 minutes. On battery: half.
    func tabSleepMinutes(chosen: Int) -> Int {
        if isLean { return min(5, chosen) }
        return onBattery ? max(5, chosen / 2) : chosen
    }

    /// How often a decorative animation should redraw: `normal` frames per
    /// second when plugged in, half that on battery.
    func frameInterval(normal fps: Double) -> TimeInterval {
        1.0 / (onBattery ? max(fps / 2, 4) : fps)
    }
}
