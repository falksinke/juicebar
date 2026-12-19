import SwiftUI
import UIKit

extension Font {
    /// Inter (bundled, SIL Open Font License), like JuiceBar on the Mac; falls back to the system font.
    static func app(_ size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        guard UIFont(name: "Inter", size: size) != nil else { return .system(size: size, weight: weight) }
        return .custom("Inter", size: size, relativeTo: style).weight(weight)
    }
}

enum Palette {
    static let accent = Color(red: 0.0, green: 0.4, blue: 1.0)            // Internxt-style blue
    static let folder = Color(red: 0.42, green: 0.71, blue: 0.96)
    static let selection = Color(red: 0.0, green: 0.4, blue: 1.0).opacity(0.10)
    static let hairline = Color.primary.opacity(0.08)
}

/// What kind of document a file is, for its icon.
enum FileKind {
    case folder, pdf, word, excel, powerpoint, image, video, audio, archive, code, text, design, other

    init(_ entry: DriveEntry) {
        if entry.isDir { self = .folder; return }
        switch entry.fileExtension {
        case "pdf": self = .pdf
        case "doc", "docx", "pages", "rtf", "odt": self = .word
        case "xls", "xlsx", "csv", "numbers", "ods", "tsv": self = .excel
        case "ppt", "pptx", "key", "odp": self = .powerpoint
        case "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tiff", "bmp", "svg", "raw", "dng": self = .image
        case "mov", "mp4", "m4v", "avi", "mkv", "webm": self = .video
        case "mp3", "m4a", "wav", "aac", "flac", "aiff", "ogg": self = .audio
        case "zip", "tar", "gz", "tgz", "7z", "rar", "dmg", "bz2", "xz": self = .archive
        case "swift", "js", "mjs", "ts", "tsx", "py", "rs", "go", "rb", "java", "c", "h", "cpp", "json", "yml", "yaml", "html", "css", "sh", "toml", "xml": self = .code
        case "txt", "md", "log": self = .text
        case "fig", "sketch", "psd", "ai", "xd": self = .design
        default: self = .other
        }
    }

    var symbol: String {
        switch self {
        case .folder: return "folder.fill"
        case .pdf: return "doc.richtext.fill"
        case .word: return "doc.text.fill"
        case .excel: return "tablecells.fill"
        case .powerpoint: return "chart.pie.fill"
        case .image: return "photo.fill"
        case .video: return "play.rectangle.fill"
        case .audio: return "waveform"
        case .archive: return "doc.zipper"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .text: return "doc.plaintext.fill"
        case .design: return "paintpalette.fill"
        case .other: return "doc.fill"
        }
    }

    var tint: Color {
        switch self {
        case .folder: return Palette.folder
        case .pdf: return Color(red: 0.89, green: 0.22, blue: 0.21)
        case .word: return Color(red: 0.16, green: 0.36, blue: 0.80)
        case .excel: return Color(red: 0.13, green: 0.55, blue: 0.29)
        case .powerpoint: return Color(red: 0.89, green: 0.37, blue: 0.20)
        case .image: return Color(red: 0.20, green: 0.62, blue: 0.75)
        case .video: return Color(red: 0.49, green: 0.33, blue: 0.85)
        case .audio: return Color(red: 0.86, green: 0.25, blue: 0.53)
        case .archive: return Color(red: 0.55, green: 0.47, blue: 0.36)
        case .code: return Color(red: 0.27, green: 0.31, blue: 0.40)
        case .text: return Color(red: 0.45, green: 0.48, blue: 0.53)
        case .design: return Color(red: 0.95, green: 0.31, blue: 0.13)
        case .other: return Color(red: 0.55, green: 0.58, blue: 0.62)
        }
    }

    var badge: String? {
        switch self {
        case .pdf: return "PDF"
        case .word: return "W"
        case .excel: return "X"
        case .powerpoint: return "P"
        default: return nil
        }
    }
}

/// A folder or file icon: a light-blue folder, a paper sheet with a coloured type mark, or a photo thumbnail.
struct FileIcon: View {
    let entry: DriveEntry
    var size: CGFloat = 40
    @EnvironmentObject private var connection: Connection

    var body: some View {
        let kind = FileKind(entry)
        Group {
            if kind == .folder {
                Image(systemName: "folder.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Palette.folder.gradient)
                    .padding(size * 0.04)
            } else if kind == .image, let api = connection.api {
                Thumbnail(entry: entry, api: api, size: size) { sheet(kind) }
            } else {
                sheet(kind)
            }
        }
        .frame(width: size, height: size)
    }

    private func sheet(_ kind: FileKind) -> some View {
        RoundedRectangle(cornerRadius: size * 0.12, style: .continuous)
            .fill(Color(.systemBackground))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.05), radius: 1, y: 1)
            .overlay {
                if let badge = kind.badge {
                    Text(badge)
                        .font(.system(size: size * (badge.count > 1 ? 0.24 : 0.36), weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, size * 0.07)
                        .padding(.vertical, size * 0.03)
                        .background(kind.tint, in: RoundedRectangle(cornerRadius: size * 0.06))
                } else {
                    Image(systemName: kind.symbol)
                        .font(.system(size: size * 0.40, weight: .semibold))
                        .foregroundStyle(kind.tint)
                }
            }
            .frame(width: size * 0.82, height: size)
    }
}

// MARK: - Thumbnails

/// Small in-memory cache of downscaled image thumbnails, keyed by server path and modification date.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    init() { cache.countLimit = 300 }

    func image(for entry: DriveEntry, api: DriveAPI, pixels: CGFloat) async -> UIImage? {
        let key = entry.path + "|" + String(entry.modified?.timeIntervalSince1970 ?? 0)
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if let running = inFlight[key] { return await running.value }
        // Skip very large originals on cellular-sized budgets; the server may downscale /api/thumb itself.
        if let size = entry.size, size > 40_000_000 { return nil }
        let task = Task<UIImage?, Never> {
            guard let data = try? await api.thumbnailData(entry), let image = UIImage(data: data) else { return nil }
            return await image.byPreparingThumbnail(ofSize: CGSize(width: pixels, height: pixels)) ?? image
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image { cache.setObject(image, forKey: key as NSString) }
        return image
    }
}

private struct Thumbnail<Fallback: View>: View {
    let entry: DriveEntry
    let api: DriveAPI
    let size: CGFloat
    @ViewBuilder let fallback: () -> Fallback
    @State private var image: UIImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous))
            } else {
                fallback()
            }
        }
        .task(id: entry.path) {
            image = await ThumbnailCache.shared.image(for: entry, api: api, pixels: size * scale * 1.5)
        }
    }
}
