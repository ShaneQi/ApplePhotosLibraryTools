import AppKit
import PhotosLibraryKit
import SwiftUI

/// The main list as a grid. An `NSCollectionView`, for the same reasons `AssetTable` is an `NSTableView`:
/// it stays fast with tens of thousands of items, and selecting works as in Finder.
struct AssetGrid: NSViewRepresentable {
    let assets: [Asset]
    let revision: Int
    let library: PhotosLibrary
    let tileSize: Double
    @Binding var selection: Set<Asset.ID>

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)

        let grid = QuickLookCollectionView()
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.allowsEmptySelection = true
        grid.backgroundColors = [.controlBackgroundColor]
        grid.register(AssetGridItem.self, forItemWithIdentifier: AssetGridItem.identifier)
        grid.setAccessibilityLabel("Photos and videos")
        grid.quickLook.item = { [weak coordinator = context.coordinator] in coordinator?.previewItem(at: $0) }
        grid.dataSource = context.coordinator
        grid.delegate = context.coordinator
        context.coordinator.grid = grid

        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
        weak var grid: QuickLookCollectionView?
        private var parent: AssetGrid
        private var shownRevision: Int?
        private var shownTileSize = 0.0

        init(_ parent: AssetGrid) { self.parent = parent }

        func update(_ new: AssetGrid) {
            parent = new
            guard let grid else { return }
            let isFirst = shownRevision == nil
            let needsReload = shownRevision != new.revision
            if needsReload {
                shownRevision = new.revision
                grid.reloadData()
            }
            if needsReload || selectedIDs(in: grid) != new.selection {
                // Setting this doesn't call the delegate.
                grid.selectionIndexPaths = new.selection.isEmpty ? [] : Set(
                    new.assets.indices.filter { new.selection.contains(new.assets[$0].id) }
                        .map { IndexPath(item: $0, section: 0) })
            }
            if shownTileSize != new.tileSize {
                let anchor = isFirst ? nil : anchorItem(in: grid)
                shownTileSize = new.tileSize
                (grid.collectionViewLayout as? NSCollectionViewFlowLayout)?.itemSize = NSSize(
                    width: new.tileSize, height: new.tileSize + AssetGridItem.captionHeight)
                for case let item as AssetGridItem in grid.visibleItems() { item.load(tileSize: new.tileSize) }
                if let anchor {
                    grid.layoutSubtreeIfNeeded()
                    grid.scrollToItems(at: [anchor], scrollPosition: .centeredVertically)
                }
            }
            if isFirst, let first = grid.selectionIndexPaths.min() {
                // Once the view has its size, show what was selected in the list.
                DispatchQueue.main.async { [weak grid] in
                    guard let grid, first.item < grid.numberOfItems(inSection: 0) else { return }
                    grid.scrollToItems(at: [first], scrollPosition: .centeredVertically)
                }
            }
            grid.quickLook.update()
        }

        /// The item to keep in view while the tiles change size: a selected one, else the middle one.
        private func anchorItem(in grid: NSCollectionView) -> IndexPath? {
            let visible = grid.indexPathsForVisibleItems().sorted()
            // At the very top, stay there.
            if grid.visibleRect.minY <= 0 { return nil }
            return visible.first(where: grid.selectionIndexPaths.contains)
                ?? (visible.isEmpty ? nil : visible[visible.count / 2])
        }

        func previewItem(at index: Int) -> QuickLookItem? {
            parent.assets.indices.contains(index) ? QuickLookItem(parent.assets[index], in: parent.library) : nil
        }

        private func selectedIDs(in grid: NSCollectionView) -> Set<Asset.ID> {
            Set(grid.selectionIndexPaths.compactMap {
                parent.assets.indices.contains($0.item) ? parent.assets[$0.item].id : nil
            })
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            parent.assets.count
        }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: AssetGridItem.identifier, for: indexPath)
            if let item = item as? AssetGridItem, parent.assets.indices.contains(indexPath.item) {
                item.show(parent.assets[indexPath.item], library: parent.library, tileSize: parent.tileSize)
            }
            return item
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            selectionChanged()
        }

        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
            selectionChanged()
        }

        private func selectionChanged() {
            guard let grid else { return }
            parent.selection = selectedIDs(in: grid)
            grid.quickLook.update()
        }
    }
}

private final class AssetGridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("AssetGridItem")
    static let captionHeight = 22.0

    private let picture = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    private let duration = NSTextField(labelWithString: "")
    private var asset: Asset?
    private var library: PhotosLibrary?
    private var shownSize: ImageLoader.Size?
    private var task: Task<Void, Never>?

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 8

        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.setAccessibilityElement(false)
        // Otherwise a large picture would push its tile open.
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            picture.setContentCompressionResistancePriority(.init(1), for: axis)
            picture.setContentHuggingPriority(.init(1), for: axis)
        }
        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caption.alignment = .center
        caption.lineBreakMode = .byTruncatingMiddle
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        duration.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        duration.textColor = .white
        duration.wantsLayer = true
        duration.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        duration.layer?.cornerRadius = 4

        for subview in [picture, caption, duration] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            picture.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            picture.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            picture.bottomAnchor.constraint(equalTo: caption.topAnchor, constant: -4),
            caption.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            caption.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            caption.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),
            duration.trailingAnchor.constraint(equalTo: picture.trailingAnchor, constant: -4),
            duration.bottomAnchor.constraint(equalTo: picture.bottomAnchor, constant: -4),
        ])
    }

    override var isSelected: Bool { didSet { showHighlight() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { showHighlight() } }

    private func showHighlight() {
        let isOn = highlightState == .forSelection || (isSelected && highlightState != .forDeselection)
        view.layer?.backgroundColor = isOn ? NSColor.controlAccentColor.cgColor : nil
        caption.textColor = isOn ? .white : .labelColor
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel()
        asset = nil
        shownSize = nil
        picture.image = nil
    }

    func show(_ asset: Asset, library: PhotosLibrary, tileSize: Double) {
        self.asset = asset
        self.library = library
        caption.stringValue = asset.filename
        view.toolTip = asset.filename
        duration.stringValue = asset.kind.isVideo ? (asset.durationText ?? "Video") : ""
        duration.isHidden = !asset.kind.isVideo
        showHighlight()
        shownSize = nil
        load(tileSize: tileSize)
    }

    func load(tileSize: Double) {
        guard let asset, let library else { return }
        let size: ImageLoader.Size = tileSize > 240 ? .largeTile : .tile
        guard size != shownSize else { return }
        shownSize = size
        task?.cancel()
        // Something smaller will do until the right size is decoded.
        picture.image = ImageLoader.cached(asset, size) ?? picture.image ?? ImageLoader.bestCached(asset)
        guard ImageLoader.cached(asset, size) == nil else { return }
        task = Task { [weak self] in
            // Skip tiles that are only flying past during a fast scroll.
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            let image = await ImageLoader.image(asset, size, in: library)
            guard !Task.isCancelled, let self, self.asset?.id == asset.id else { return }
            if let image { self.picture.image = image }
        }
    }
}
