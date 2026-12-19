import SwiftUI

/// The floating upload card: "Around 20 seconds left", collapse and close, and one row per file
/// (Uploaded ✓, a progress bar with percentage, or Waiting to upload).
struct UploadPanel: View {
    @EnvironmentObject private var uploads: UploadManager
    @EnvironmentObject private var connection: Connection
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(spacing: 0) {
            header
            if !uploads.isCollapsed {
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(uploads.items) { item in
                            UploadRow(item: item)
                            if item.id != uploads.items.last?.id { Divider().padding(.leading, 64) }
                        }
                    }
                }
                .frame(maxHeight: 300)
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: sizeClass == .regular ? 400 : .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.hairline))
        .shadow(color: .black.opacity(0.12), radius: 24, y: 8)
        .animation(.easeInOut(duration: 0.2), value: uploads.isCollapsed)
    }

    private var header: some View {
        HStack(spacing: 12) {
            if uploads.pending.isEmpty {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(uploads.headline)
                .font(.app(16, weight: .medium))
                .lineLimit(1)
            Spacer()
            Button { uploads.isCollapsed.toggle() } label: {
                Image(systemName: uploads.isCollapsed ? "chevron.up" : "chevron.down")
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel(uploads.isCollapsed ? "Expand" : "Collapse")
            Button { uploads.close() } label: {
                Image(systemName: "xmark").frame(width: 32, height: 32)
            }
            .accessibilityLabel(uploads.pending.isEmpty ? "Close" : "Cancel uploads and close")
        }
        .font(.system(size: 15, weight: .medium))
        .foregroundStyle(.primary)
        .tint(.secondary)
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
    }
}

private struct UploadRow: View {
    let item: UploadItem
    @EnvironmentObject private var uploads: UploadManager
    @EnvironmentObject private var connection: Connection

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                FileIcon(entry: DriveEntry(name: item.name, path: item.destination, isDir: false), size: 36)
                statusBadge.offset(x: 4, y: 4)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.app(15, weight: .medium)).lineLimit(1).truncationMode(.middle)
                status
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var statusBadge: some View {
        switch item.state {
        case .uploaded:
            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.multicolor).foregroundStyle(.white, .green).font(.system(size: 16))
        case .uploading:
            Image(systemName: "arrow.up.circle.fill").foregroundStyle(.white, Palette.accent).font(.system(size: 16))
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.white, .red).font(.system(size: 16))
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var status: some View {
        switch item.state {
        case .waiting:
            Text("Waiting to upload").font(.app(13)).foregroundStyle(.secondary)
        case .uploading(let fraction):
            HStack(spacing: 8) {
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.app(13)).foregroundStyle(Palette.accent).monospacedDigit()
                    .frame(minWidth: 34, alignment: .leading)
                ProgressView(value: fraction).tint(Palette.accent)
            }
        case .uploaded:
            Text("Uploaded").font(.app(13)).foregroundStyle(.green)
        case .failed(let message):
            Text(message).font(.app(13)).foregroundStyle(.red).lineLimit(2)
        case .cancelled:
            Text("Cancelled").font(.app(13)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch item.state {
        case .waiting:
            Button { uploads.cancel(item) } label: { Image(systemName: "clock") }
                .foregroundStyle(.secondary)
                .accessibilityLabel("Waiting. Tap to cancel")
        case .uploading:
            Button { uploads.cancel(item) } label: { Image(systemName: "xmark") }
                .foregroundStyle(.secondary)
                .accessibilityLabel("Cancel upload")
        case .failed, .cancelled:
            if let api = connection.api {
                Button { uploads.retry(item, api: api) } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Retry")
            }
        case .uploaded:
            EmptyView()
        }
    }
}
