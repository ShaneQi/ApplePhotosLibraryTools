import AppKit
import PhotosLibraryKit
import QuickLookUI

/// A table that opens Quick Look with the space bar, as Finder does.
final class QuickLookTableView: NSTableView, @preconcurrency QLPreviewPanelDataSource,
    @preconcurrency QLPreviewPanelDelegate {
    /// The item to preview for a row.
    var previewItem: ((Int) -> QuickLookItem?)?
    private var items: [QuickLookItem] = []

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.charactersIgnoringModifiers == " ", modifiers.isEmpty else { return super.keyDown(with: event) }
        if !event.isARepeat { toggleQuickLook() }
    }

    private func toggleQuickLook() {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        } else if !selectedRowIndexes.isEmpty {
            QLPreviewPanel.shared()?.makeKeyAndOrderFront(nil)
        }
    }

    /// Shows the current selection, if Quick Look is open for this table.
    func updateQuickLook() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
              panel.isVisible, panel.dataSource === self else { return }
        let new = selectedItems()
        guard new.map(\.id) != items.map(\.id) else { return }
        items = new
        panel.reloadData()
    }

    private func selectedItems() -> [QuickLookItem] { selectedRowIndexes.compactMap { previewItem?($0) } }

    // MARK: - Panel control

    // AppKit declares these without an actor, but only calls them on the main thread.

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { takePanel() } }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { releasePanel() } }

    private func takePanel() {
        items = selectedItems()
        QLPreviewPanel.shared()?.dataSource = self
        QLPreviewPanel.shared()?.delegate = self
    }

    private func releasePanel() {
        QLPreviewPanel.shared()?.dataSource = nil
        QLPreviewPanel.shared()?.delegate = nil
        items = []
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { items.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        items.indices.contains(index) ? items[index] : nil
    }

    /// Up and down keep moving through the list while the panel is in front.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown,
              [.upArrow, .downArrow].contains(event.specialKey) else { return false }
        keyDown(with: event)
        return true
    }

    /// Where the panel zooms from and to.
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        guard let item = item as? QuickLookItem, let window,
              let row = selectedRowIndexes.first(where: { previewItem?($0)?.id == item.id }) else { return .zero }
        let frame = rect(ofRow: row).intersection(visibleRect)
        return frame.isEmpty ? .zero : window.convertToScreen(convert(frame, to: nil))
    }
}

final class QuickLookItem: NSObject, QLPreviewItem {
    let id: Asset.ID
    let previewItemURL: URL?
    let previewItemTitle: String?

    init(_ asset: Asset, in library: PhotosLibrary) {
        id = asset.id
        previewItemURL = library.quickLookURL(for: asset)
        previewItemTitle = asset.title ?? asset.filename
    }
}
