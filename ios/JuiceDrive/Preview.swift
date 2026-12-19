import SwiftUI
import UIKit
import QuickLook

/// Downloads a file and shows it in Quick Look (PDFs, Office files, images, video, audio, text…).
struct FilePreview: View {
    let entry: DriveEntry
    @EnvironmentObject private var connection: Connection
    @Environment(\.dismiss) private var dismiss
    @State private var local: URL?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let local {
                    QuickLookView(url: local)
                        .ignoresSafeArea(edges: .bottom)
                } else if let error {
                    ContentUnavailableView("Couldn't open “\(entry.name)”", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    VStack(spacing: 16) {
                        FileIcon(entry: entry, size: 72)
                        ProgressView("Downloading…")
                            .font(.app(15))
                    }
                }
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                if let local {
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareLink(item: local) { Image(systemName: "square.and.arrow.up") }
                    }
                }
            }
        }
        .task {
            guard local == nil, let api = connection.api else { return }
            do { local = try await api.download(entry) }
            catch { self.error = error.localizedDescription }
        }
        .onDisappear {
            if let local { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        }
    }
}

struct QuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        context.coordinator.url = url
        controller.reloadData()
    }

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}

/// The system share sheet, for "Save to Files", AirDrop, Mail and so on.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
