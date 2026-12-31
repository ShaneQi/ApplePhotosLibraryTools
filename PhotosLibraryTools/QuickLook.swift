import AppKit
import PhotosLibraryKit
import QuickLookUI

/// Opens Quick Look with the space bar for the selected items of a view, as Finder does.
/// The view passes on the panel control methods, which AppKit only sends to responders.
@MainActor
final class QuickLook: NSObject, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    /// The item to preview at a position in the view.
    var item: ((Int) -> QuickLookItem?)?
    private weak var view: NSView?
    private let selection: () -> [Int]
    /// Where the item at a position is, in the view's coordinates.
    private let frame: (Int) -> NSRect?
    /// Keys that keep moving through the view while the panel is in front.
    private let navigationKeys: Set<NSEvent.SpecialKey>
    private var items: [QuickLookItem] = []

    init(view: NSView, navigationKeys: Set<NSEvent.SpecialKey>, selection: @escaping () -> [Int],
         frame: @escaping (Int) -> NSRect?) {
        self.view = view
        self.navigationKeys = navigationKeys
        self.selection = selection
        self.frame = frame
    }

    /// Returns whether the event was the space bar.
    func handleKeyDown(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.charactersIgnoringModifiers == " ", modifiers.isEmpty else { return false }
        if !event.isARepeat { toggle() }
        return true
    }

    private func toggle() {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        } else if !selection().isEmpty {
            QLPreviewPanel.shared()?.makeKeyAndOrderFront(nil)
        }
    }

    /// Shows the current selection, if Quick Look is open for this view.
    func update() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
              panel.isVisible, panel.dataSource === self else { return }
        let new = selectedItems()
        guard new.map(\.id) != items.map(\.id) else { return }
        items = new
        panel.reloadData()
    }

    private func selectedItems() -> [QuickLookItem] { selection().compactMap { item?($0) } }

    // MARK: - Panel

    func takePanel() {
        items = selectedItems()
        QLPreviewPanel.shared()?.dataSource = self
        QLPreviewPanel.shared()?.delegate = self
    }

    func releasePanel() {
        QLPreviewPanel.shared()?.dataSource = nil
        QLPreviewPanel.shared()?.delegate = nil
        items = []
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { items.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        items.indices.contains(index) ? items[index] : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown, let key = event.specialKey, navigationKeys.contains(key) else { return false }
        // With several items open, left and right go through those instead.
        if items.count > 1, key == .leftArrow || key == .rightArrow { return false }
        view?.keyDown(with: event)
        return true
    }

    /// Where the panel zooms from and to.
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor previewItem: (any QLPreviewItem)!) -> NSRect {
        guard let previewItem = previewItem as? QuickLookItem, let view, let window = view.window,
              let index = selection().first(where: { item?($0)?.id == previewItem.id }) else { return .zero }
        let visible = (frame(index) ?? .zero).intersection(view.visibleRect)
        return visible.isEmpty ? .zero : window.convertToScreen(view.convert(visible, to: nil))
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

// AppKit declares the panel control methods without an actor, but only calls them on the main thread.

final class QuickLookTableView: NSTableView {
    private(set) lazy var quickLook = QuickLook(
        view: self, navigationKeys: [.upArrow, .downArrow],
        selection: { [weak self] in self.map { Array($0.selectedRowIndexes) } ?? [] },
        frame: { [weak self] in self?.rect(ofRow: $0) })

    override func keyDown(with event: NSEvent) {
        if !quickLook.handleKeyDown(event) { super.keyDown(with: event) }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { quickLook.takePanel() } }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { quickLook.releasePanel() } }
}

final class QuickLookCollectionView: NSCollectionView {
    private(set) lazy var quickLook = QuickLook(
        view: self, navigationKeys: [.upArrow, .downArrow, .leftArrow, .rightArrow],
        selection: { [weak self] in self?.selectionIndexPaths.map(\.item).sorted() ?? [] },
        frame: { [weak self] in self?.layoutAttributesForItem(at: IndexPath(item: $0, section: 0))?.frame })

    /// The layout asks for the width while it is still changing, so let it ask again afterwards.
    override func setFrameSize(_ newSize: NSSize) {
        let isNewWidth = newSize.width != frame.width
        super.setFrameSize(newSize)
        if isNewWidth { collectionViewLayout?.invalidateLayout() }
    }

    /// Where a range starts: the item last clicked without Shift.
    private var anchor: Int?

    /// Shift-click selects a range, as in the list. On its own, `NSCollectionView` only adds the item.
    override func mouseDown(with event: NSEvent) {
        let clicked = indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item
        let modifiers = event.modifierFlags.intersection([.command, .shift])
        guard modifiers == .shift, let clicked else {
            super.mouseDown(with: event)
            if modifiers != .shift { anchor = clicked }
            return
        }
        // After moving with the arrow keys, the range starts at the item they reached.
        let selected = selectionIndexPaths.map(\.item)
        let start = selected.count == 1 ? selected[0] : anchor.flatMap { selected.contains($0) ? $0 : nil }
            ?? selected.min() ?? clicked
        anchor = start
        window?.makeFirstResponder(self)
        let range = Set((min(start, clicked)...max(start, clicked)).map { IndexPath(item: $0, section: 0) })
        selectionIndexPaths = range
        // Setting the selection doesn't tell the delegate.
        delegate?.collectionView?(self, didSelectItemsAt: range)
    }

    override func keyDown(with event: NSEvent) {
        if !quickLook.handleKeyDown(event) { super.keyDown(with: event) }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { quickLook.takePanel() } }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { quickLook.releasePanel() } }
}
