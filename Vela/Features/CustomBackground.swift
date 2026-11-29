import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Your own picture behind Vela's glass (Settings ▸ Appearance ▸ Background).
/// Vela keeps a copy in its support folder, so moving or deleting the
/// original doesn't break it.
@MainActor
enum CustomBackground {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Vela/Backgrounds", isDirectory: true)
    }

    static func load(_ name: String?) -> NSImage? {
        guard let name, !name.contains("/") else { return nil }
        return NSImage(contentsOf: folder.appendingPathComponent(name))
    }

    static func remove(_ name: String?) {
        guard let name, !name.contains("/") else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }

    /// Asks for a picture and makes it the background.
    static func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a picture for Vela's background"
        guard panel.runModal() == .OK, let source = panel.url else { return }
        set(from: source)
    }

    static func set(from source: URL) {
        guard let image = NSImage(contentsOf: source) else { return }
        // Big photos are scaled down to 2560 pixels wide, enough for any
        // window, so they don't use much memory.
        let data = scaledJPEG(image, maxWidth: 2560) ?? (try? Data(contentsOf: source))
        guard let data else { return }
        let appearance = Appearance.shared
        let name = "background-\(UUID().uuidString.prefix(8)).jpg"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch { return }
        remove(appearance.settings.backgroundImageName)
        appearance.settings.backgroundImageName = name
        appearance.backgroundImage = load(name)
    }

    static func clear() {
        let appearance = Appearance.shared
        remove(appearance.settings.backgroundImageName)
        appearance.settings.backgroundImageName = nil
        appearance.backgroundImage = nil
    }

    private static func scaledJPEG(_ image: NSImage, maxWidth: CGFloat) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, maxWidth / CGFloat(cg.width))
        let width = Int(CGFloat(cg.width) * scale), height = Int(CGFloat(cg.height) * scale)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: 0.88])
    }
}

/// Settings ▸ Appearance: background picture and glow colors.
struct CustomBackgroundSection: View {
    var body: some View {
        @Bindable var appearance = Appearance.shared
        Section {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Nightglass.background)
                    if let picture = appearance.backgroundImage {
                        Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: 96, height: 60).clipped()
                            .overlay(Color.black.opacity(appearance.settings.backgroundDim ?? 0.45))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 96, height: 60)
                VStack(alignment: .leading, spacing: 6) {
                    Button(appearance.backgroundImage == nil ? "Choose a Picture…" : "Change Picture…") {
                        CustomBackground.choose()
                    }
                    if appearance.backgroundImage != nil {
                        Button("Remove Picture") { CustomBackground.clear() }
                    }
                }
            }
            .padding(.vertical, 2)
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                guard let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in CustomBackground.set(from: url) }
                }
                return true
            }

            if appearance.backgroundImage != nil {
                LabeledContent("Darken picture") {
                    Slider(value: Binding(get: { appearance.settings.backgroundDim ?? 0.45 },
                                          set: { appearance.settings.backgroundDim = $0 }),
                           in: 0...0.85)
                        .frame(width: 200)
                }
            }

            GlowColorRow(title: "Top glow", value: $appearance.settings.customGlowTop, themeValue: appearance.theme.glowTop)
            GlowColorRow(title: "Bottom glow", value: $appearance.settings.customGlowBottom, themeValue: appearance.theme.glowBottom)
        } header: {
            Text("Background")
        } footer: {
            Text("The picture shows through the glass on the toolbar, tab bar and New Tab page. Drop a picture here or choose one.")
        }
    }
}

private struct GlowColorRow: View {
    let title: String
    @Binding var value: UInt32?
    let themeValue: UInt32

    var body: some View {
        HStack {
            ColorPicker(title, selection: Binding(
                get: { Color(hex: value ?? themeValue) },
                set: { value = $0.hexValue }
            ), supportsOpacity: false)
            if value != nil {
                Button("Use theme's") { value = nil }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
    }
}
