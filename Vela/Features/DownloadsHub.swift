import AppKit
import Observation
import QuickLookThumbnailing
import Quartz
import SwiftUI

/// One file Vela downloaded, remembered after you quit.
struct DownloadRecord: Identifiable, Codable, Equatable {
    var id = UUID()
    var filename: String
    var path: String
    var sourcePage: String?
    var date: Date
    var size: Int64

    var url: URL { URL(fileURLWithPath: path) }
    var kind: DownloadKind { DownloadKind(filename: filename) }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
}

/// How the Downloads hub sorts files.
enum DownloadKind: String, CaseIterable, Identifiable {
    case all, images, documents, media, archives, apps, other
    var id: String { rawValue }

    var name: String {
        switch self {
        case .all: "All"
        case .images: "Images"
        case .documents: "Documents"
        case .media: "Video & Audio"
        case .archives: "Archives"
        case .apps: "Apps & Installers"
        case .other: "Other"
        }
    }

    var icon: String {
        switch self {
        case .all: "tray.full"
        case .images: "photo"
        case .documents: "doc.text"
        case .media: "play.rectangle"
        case .archives: "archivebox"
        case .apps: "shippingbox"
        case .other: "doc"
        }
    }

    init(filename: String) {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "svg", "tiff", "bmp", "avif": self = .images
        case "pdf", "doc", "docx", "pages", "txt", "rtf", "md", "csv", "xls", "xlsx", "numbers",
             "ppt", "pptx", "key", "epub", "odt", "json": self = .documents
        case "mp4", "mov", "m4v", "webm", "mkv", "avi", "mp3", "m4a", "wav", "aac", "flac", "ogg": self = .media
        case "zip", "gz", "tgz", "bz2", "xz", "7z", "rar", "tar": self = .archives
        case "dmg", "pkg", "app", "mpkg", "iso": self = .apps
        default: self = .other
        }
    }
}

/// The Downloads hub (⌥⌘L): every file Vela downloaded, sorted by type, with
/// previews, and an optional clean-up that moves old downloads to the Trash.
@MainActor
@Observable
final class DownloadHistory {
    static let shared = DownloadHistory()

    private(set) var records: [DownloadRecord] = []
    var isHubVisible = false

    /// Move downloads older than this many days to the Trash (0 = never).
    var cleanUpAfterDays = UserDefaults.standard.integer(forKey: "vela.downloadCleanupDays") {
        didSet { UserDefaults.standard.set(cleanUpAfterDays, forKey: "vela.downloadCleanupDays") }
    }

    private static let key = "vela.downloadHistory"
    private static let limit = 1000

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([DownloadRecord].self, from: data) {
            records = saved
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    func record(_ item: DownloadItem, at url: URL) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        records.removeAll { $0.path == url.path }
        records.insert(DownloadRecord(filename: url.lastPathComponent, path: url.path,
                                      sourcePage: item.pageURL.map(BrowserStore.siteName),
                                      date: Date(), size: size), at: 0)
        if records.count > Self.limit { records.removeLast(records.count - Self.limit) }
        save()
    }

    func forget(_ record: DownloadRecord) {
        records.removeAll { $0.id == record.id }
        save()
    }

    /// Forgets files you deleted or moved yourself.
    func forgetMissing() {
        records.removeAll { !$0.exists }
        save()
    }

    func moveToTrash(_ record: DownloadRecord) {
        try? FileManager.default.trashItem(at: record.url, resultingItemURL: nil)
        forget(record)
    }

    /// Downloads old enough for clean-up. Only files Vela downloaded are ever
    /// touched, never anything else in your Downloads folder.
    var oldRecords: [DownloadRecord] {
        guard cleanUpAfterDays > 0 else { return [] }
        let cutoff = Date().addingTimeInterval(-Double(cleanUpAfterDays) * 86_400)
        return records.filter { $0.date < cutoff && $0.exists }
    }

    /// Runs at launch and once a day. Files go to the Trash, so you can get them back.
    @discardableResult
    func cleanUp() -> Int {
        let old = oldRecords
        for record in old { moveToTrash(record) }
        return old.count
    }
}

extension DownloadKind {
    func matches(_ record: DownloadRecord) -> Bool { self == .all || record.kind == self }
}

// MARK: - Views

struct DownloadsHubView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var kind: DownloadKind = .all
    @State private var search = ""
    @State private var selection: DownloadRecord.ID?

    var body: some View {
        @Bindable var history = DownloadHistory.shared
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = history.records.filter {
            kind.matches($0) && (query.isEmpty || $0.filename.lowercased().contains(query)
                                 || ($0.sourcePage ?? "").contains(query))
        }

        VStack(spacing: 0) {
            HStack {
                Label("Downloads", systemImage: "arrow.down.circle")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                TextField("Search", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(DownloadKind.allCases) { option in
                        let count = history.records.filter { option.matches($0) }.count
                        Button {
                            kind = option
                        } label: {
                            Label("\(option.name) \(count)", systemImage: option.icon)
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(kind == option ? Nightglass.accent.opacity(0.85) : Color.white.opacity(0.07)))
                                .foregroundStyle(kind == option ? .white : Nightglass.secondaryText)
                        }
                        .buttonStyle(.plain)
                        .opacity(count == 0 && option != .all ? 0.45 : 1)
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 10)

            Rectangle().fill(Nightglass.stroke).frame(height: 1)

            if shown.isEmpty {
                ContentUnavailableView(history.records.isEmpty ? "No downloads yet" : "Nothing here",
                                       systemImage: kind.icon,
                                       description: Text(history.records.isEmpty
                                                         ? "Files you download in Vela show up here, sorted by type."
                                                         : "No \(kind.name.lowercased()) match."))
            } else {
                List(selection: $selection) {
                    ForEach(shown) { record in
                        DownloadRecordRow(record: record)
                            .tag(record.id)
                    }
                }
                .listStyle(.inset)
                .onKeyPress(.space) {
                    if let record = shown.first(where: { $0.id == selection }) { QuickLook.shared.show(record.url) }
                    return .handled
                }
            }

            Rectangle().fill(Nightglass.stroke).frame(height: 1)
            HStack {
                Picker("Move old downloads to the Trash", selection: $history.cleanUpAfterDays) {
                    Text("Never").tag(0)
                    Text("After 7 days").tag(7)
                    Text("After 30 days").tag(30)
                    Text("After 90 days").tag(90)
                }
                .frame(width: 330)
                Spacer()
                let old = history.oldRecords.count
                if old > 0 {
                    Button("Clean Up \(old) Now") { history.cleanUp() }
                }
            }
            .font(.system(size: 12))
            .padding(12)
        }
        .frame(width: 680, height: 560)
        .onAppear { history.forgetMissing() }
    }
}

private struct DownloadRecordRow: View {
    let record: DownloadRecord
    @State private var thumbnail: NSImage?
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: record.kind.icon)
                        .font(.system(size: 18))
                        .foregroundStyle(Nightglass.accent)
                }
            }
            .frame(width: 40, height: 40)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.05)))

            VStack(alignment: .leading, spacing: 3) {
                Text(record.filename)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(ByteCountFormatter.string(fromByteCount: record.size, countStyle: .file))
                    Text("·")
                    Text(record.date.formatted(.relative(presentation: .named)))
                    if let site = record.sourcePage {
                        Text("·")
                        Text(site).lineLimit(1)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Nightglass.mutedText)
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                Button { QuickLook.shared.show(record.url) } label: { Image(systemName: "eye") }
                    .help("Preview (Space)")
                Button { NSWorkspace.shared.activateFileViewerSelecting([record.url]) } label: { Image(systemName: "folder") }
                    .help("Show in Finder")
                Button { DownloadHistory.shared.moveToTrash(record) } label: { Image(systemName: "trash") }
                    .help("Move to Trash")
            }
            .buttonStyle(.borderless)
            .opacity(isHovered ? 1 : 0.4)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(record.url) }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(record.url) }
            Button("Preview") { QuickLook.shared.show(record.url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([record.url]) }
            Divider()
            Button("Remove from List") { DownloadHistory.shared.forget(record) }
            Button("Move to Trash") { DownloadHistory.shared.moveToTrash(record) }
        }
        .task(id: record.path) {
            let request = QLThumbnailGenerator.Request(fileAt: record.url, size: CGSize(width: 80, height: 80),
                                                       scale: 2, representationTypes: .thumbnail)
            if let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                thumbnail = result.nsImage
            }
        }
    }
}

/// Shows a file in macOS's Quick Look window (the Space-bar preview).
@MainActor
final class QuickLook: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLook()
    private var url: URL?

    func show(_ url: URL) {
        self.url = url
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { url as NSURL? }
    }
}
