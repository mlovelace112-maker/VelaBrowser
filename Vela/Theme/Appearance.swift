import AppKit
import Observation
import SwiftUI

/// A color scheme for Vela. Every theme is dark and glassy; they differ in mood.
struct Theme: Identifiable, Equatable {
    let id: String
    let name: String
    let background: UInt32
    let accent: UInt32
    /// A warm second color (loading bar, warnings, pop-up notices).
    let warm: UInt32
    /// A cool third color (secure lock, "kept" sites, the music bar).
    let cool: UInt32
    /// The two soft glows behind the glass.
    let glowTop: UInt32
    let glowBottom: UInt32
    /// Themes past the first six unlock as you level up in Play (0 = always available).
    var unlockLevel: Int = 0

    static let all: [Theme] = [
        Theme(id: "nightglass", name: "Nightglass", background: 0x07080C, accent: 0x8B7CFF,
              warm: 0xE8875F, cool: 0x4FD1A5, glowTop: 0x2A1F5C, glowBottom: 0x0F3A4A),
        Theme(id: "aurora", name: "Aurora", background: 0x050F0D, accent: 0x4FD1A5,
              warm: 0xF2C14E, cool: 0x5B9CFF, glowTop: 0x0E3B33, glowBottom: 0x1B2B5C),
        Theme(id: "ember", name: "Ember", background: 0x0E0806, accent: 0xFF8A5B,
              warm: 0xF2C14E, cool: 0x7FD8C4, glowTop: 0x4A1E10, glowBottom: 0x3A1030),
        Theme(id: "ocean", name: "Deep Ocean", background: 0x050A14, accent: 0x5B9CFF,
              warm: 0xFFB38A, cool: 0x4FD1A5, glowTop: 0x0F2A5C, glowBottom: 0x0A3A4A),
        Theme(id: "rose", name: "Rosé", background: 0x0D0709, accent: 0xF07FB4,
              warm: 0xFFB38A, cool: 0xB9ADFF, glowTop: 0x4A1430, glowBottom: 0x2A1F5C),
        Theme(id: "graphite", name: "Graphite", background: 0x0B0B0C, accent: 0xD0D3DA,
              warm: 0xE8875F, cool: 0x8FD6B8, glowTop: 0x1E1F24, glowBottom: 0x16171A),
        // Unlocked by leveling up (see Play/PlayModels.swift).
        Theme(id: "supernova", name: "Supernova", background: 0x0C0610, accent: 0xFF5DA2,
              warm: 0xFFC65C, cool: 0x7FD8C4, glowTop: 0x5C1F4A, glowBottom: 0x3A1F6C, unlockLevel: 2),
        Theme(id: "cosmic-candy", name: "Cosmic Candy", background: 0x080A14, accent: 0x7FE3FF,
              warm: 0xFF9AD5, cool: 0xB9FF9A, glowTop: 0x1F3A6C, glowBottom: 0x5C1F5A, unlockLevel: 4),
        Theme(id: "solar-flare", name: "Solar Flare", background: 0x100804, accent: 0xFFB347,
              warm: 0xFF6B3D, cool: 0xFFE27A, glowTop: 0x5C2A0A, glowBottom: 0x4A0F1A, unlockLevel: 6),
        Theme(id: "emerald-nebula", name: "Emerald Nebula", background: 0x04100A, accent: 0x5BFFB0,
              warm: 0xFFD166, cool: 0x7FD8FF, glowTop: 0x0A4A2A, glowBottom: 0x1A2A5C, unlockLevel: 8),
        Theme(id: "galaxy-gold", name: "Galaxy Gold", background: 0x07060A, accent: 0xFFD166,
              warm: 0xFF8A5B, cool: 0xB9ADFF, glowTop: 0x3A2A0A, glowBottom: 0x2A1F5C, unlockLevel: 10),
    ]
}

/// When Lean mode turns on: never, while the Mac is unplugged, or always.
enum LeanMode: String, Codable, CaseIterable {
    case off, onBattery, always

    var title: String {
        switch self {
        case .off: "Off"
        case .onBattery: "On battery"
        case .always: "Always"
        }
    }
}

/// Everything you can customize about how Vela looks. Saved between launches.
struct AppearanceSettings: Codable, Equatable {
    var themeID = "nightglass"
    /// Your own accent color, replacing the theme's (nil = use the theme's).
    var customAccent: UInt32?
    /// How strong the colored glows behind the glass are, 0 to 1.
    var glowIntensity = 1.0
    var animationsEnabled = true
    /// The old Battery saver switch (Dec 3). Lean mode replaced it; kept so
    /// saved settings still load. See `lean`.
    var batterySaver: Bool?
    /// When Lean mode is on (nil = On battery). See App/Energy.swift.
    var leanMode: LeanMode?
    /// Things you chose to keep while Lean mode is on (nil = drop them).
    var leanKeepsGlass: Bool?
    var leanKeepsNewTabPhoto: Bool?
    var leanKeepsPip: Bool?

    /// When Lean mode is on. Every new setting here is optional, because
    /// this struct has no custom decoder: a non-optional field would make
    /// older saved settings fail to load and reset.
    var lean: LeanMode { leanMode ?? .onBattery }
    /// Your own glow colors, replacing the theme's (nil = use the theme's).
    var customGlowTop: UInt32?
    var customGlowBottom: UInt32?
    /// A picture of yours behind the glass (file name in Vela's support folder).
    var backgroundImageName: String?
    /// How much the picture is darkened so text stays readable, 0 to 1 (nil = 0.45).
    var backgroundDim: Double?

    // Window elements
    var showBookmarksBar = true
    var compactTabs = false
    var showShareButton = true
    var showBookmarksButton = true

    // New Tab page
    var showGreeting = true
    var showShortcuts = true
    var showBlockedStats = true
}

/// The current look of the app. Views read colors through `Nightglass`, which
/// reads them from here, so changing a theme recolors the whole app instantly.
@MainActor
@Observable
final class Appearance {
    static let shared = Appearance()

    var settings: AppearanceSettings {
        didSet { save() }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(AppearanceSettings.self, from: data) {
            settings = saved
        } else {
            settings = AppearanceSettings()
        }
        backgroundImage = CustomBackground.load(settings.backgroundImageName)
    }

    /// Your background picture, loaded once (see CustomBackground.swift).
    var backgroundImage: NSImage?

    var theme: Theme {
        Theme.all.first { $0.id == settings.themeID } ?? Theme.all[0]
    }

    /// Colors borrowed from the album playing on Spotify (Play ▸ mood
    /// theming), or nil. Not saved: it follows the music.
    var mood: MoodPalette?

    var accent: Color { Color(hex: mood?.accent ?? settings.customAccent ?? theme.accent) }
    /// The two soft glows behind the glass, tinted by the music when it's on.
    var glowTop: UInt32 { mood?.glowTop ?? settings.customGlowTop ?? theme.glowTop }
    var glowBottom: UInt32 { mood?.glowBottom ?? settings.customGlowBottom ?? theme.glowBottom }

    func reset() {
        CustomBackground.remove(settings.backgroundImageName)
        backgroundImage = nil
        settings = AppearanceSettings()
    }

    private static let key = "vela.appearance"

    private func save() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

extension Color {
    /// The color as a 0xRRGGBB number, for saving a custom accent.
    var hexValue: UInt32? {
        guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        let r = UInt32((rgb.redComponent * 255).rounded())
        let g = UInt32((rgb.greenComponent * 255).rounded())
        let b = UInt32((rgb.blueComponent * 255).rounded())
        return (r << 16) | (g << 8) | b
    }
}
