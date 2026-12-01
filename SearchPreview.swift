import AppKit
import QuickLookUI

/// Installed in the panel's responder chain. The Quick Look panel and file URL are
/// only handed to Quick Look after an explicit preview request.
final class SearchPreviewController: NSResponder, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private var item: NSURL?
    private weak var previewPanel: QLPreviewPanel?

    func attach(to window: NSWindow?) {
        guard let window, window.nextResponder !== self else { return }
        nextResponder = window.nextResponder
        window.nextResponder = self
    }

    func show(_ hit: SearchHit, from window: NSWindow?) {
        attach(to: window)
        item = hit.url as NSURL
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.updateController()
        guard panel.currentController as AnyObject? === self else { return }
        previewPanel = panel
        panel.reloadData()
        // Keep the search editor (and its query) in place while the preview is visible.
        panel.orderFront(nil)
    }

    func updateSelection(_ hit: SearchHit?) {
        guard let panel = previewPanel, panel.isVisible,
              panel.currentController as AnyObject? === self, let hit else { return }
        item = hit.url as NSURL
        panel.reloadData()
    }

    func close() -> Bool {
        guard let panel = previewPanel, panel.isVisible else { return false }
        panel.orderOut(nil)
        return true
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { item != nil }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { item == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { item }
}
