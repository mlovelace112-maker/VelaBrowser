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
                MainActor.assumeIsolated { Energy.shared.onBattery = Energy.readOnBattery() }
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

    /// Settings ▸ Appearance ▸ Battery saver, or macOS Low Power Mode, while
    /// on battery: no decorative animation at all.
    var savingHard: Bool {
        lowPowerMode || (onBattery && Appearance.shared.settings.batterySaver == true)
    }

    /// Whether decorative animations (glows, moving backgrounds, Pip) should
    /// run in a window whose state is `windowState`. Only in the window
    /// you're using, only while it can be seen, and never while saving hard.
    func allowsDecoration(in windowState: ControlActiveState) -> Bool {
        Appearance.shared.settings.animationsEnabled
            && windowState == .key && appIsActive && appIsVisible && !savingHard
    }

    /// How often a decorative animation should redraw: `normal` frames per
    /// second when plugged in, half that on battery.
    func frameInterval(normal fps: Double) -> TimeInterval {
        1.0 / (onBattery ? max(fps / 2, 4) : fps)
    }
}
