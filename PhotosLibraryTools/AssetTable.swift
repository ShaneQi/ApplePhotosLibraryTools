import AppKit
import PhotosLibraryKit
import SwiftUI

/// An `NSTableView` rather than SwiftUI's `Table`: it stays fast with tens of thousands of rows, and
/// remembers column order, widths and visibility.
struct AssetTable: NSViewRepresentable {
    let assets: [Asset]
    let revision: Int
    let library: PhotosLibrary
    @Binding var selection: Set<Asset.ID>
    @Binding var sort: AssetSortOrder
    /// The space bar.
    let onOpen: () -> Void
    let onDoubleClick: () -> Void
    /// Right-clicking, once the item is selected.
    let onMenu: () -> NSMenu?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = AssetTableView()
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.rowHeight = 32
        table.setAccessibilityLabel("Photos and videos")

        for column in AssetColumn.allCases {
            let tableColumn = NSTableColumn(identifier: .init(column.rawValue))
            tableColumn.title = column.label
            tableColumn.width = column.width
            tableColumn.minWidth = 40
            tableColumn.isHidden = column.isHiddenByDefault
            tableColumn.headerCell.alignment = column.isNumeric ? .right : .left
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(
                key: column.rawValue, ascending: column.sortsAscendingFirst)
            table.addTableColumn(tableColumn)
        }
        table.autosaveName = "AssetTable"
        table.autosaveTableColumns = true
        placeNewColumns(in: table)
        // After autosave, which restores its own sort order: the model's is the one in effect.
        table.sortDescriptors = [NSSortDescriptor(key: sort.column.rawValue, ascending: sort.ascending)]
        table.onOpen = { [weak coordinator = context.coordinator] in coordinator?.open() }
        table.onMenu = { [weak coordinator = context.coordinator] in coordinator?.menu() }
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.doubleClicked)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator

        let menu = NSMenu()
        menu.delegate = context.coordinator
        table.headerView?.menu = menu
        context.coordinator.table = table

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        return scroll
    }

    /// A restored layout puts columns it doesn't know last, so move those to their usual place, once.
    private func placeNewColumns(in table: NSTableView) {
        let key = "knownColumns"
        let all = AssetColumn.allCases
        // The list wasn't saved before Types was added.
        let known = UserDefaults.standard.stringArray(forKey: key)
            ?? all.filter { $0 != .types }.map(\.rawValue)
        for (previous, column) in zip(all, all.dropFirst()) where !known.contains(column.rawValue) {
            let from = table.column(withIdentifier: .init(column.rawValue))
            let after = table.column(withIdentifier: .init(previous.rawValue))
            guard from >= 0, after >= 0 else { continue }
            table.moveColumn(from, toColumn: from > after ? after + 1 : after)
        }
        UserDefaults.standard.set(all.map(\.rawValue), forKey: key)
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        weak var table: AssetTableView?
        private var parent: AssetTable
        private var shownRevision: Int?
        private var isApplyingSelection = false

        init(_ parent: AssetTable) { self.parent = parent }

        func update(_ new: AssetTable) {
            parent = new
            guard let table else { return }
            let isFirst = shownRevision == nil
            let needsReload = shownRevision != new.revision
            if needsReload {
                shownRevision = new.revision
                isApplyingSelection = true
                table.reloadData()
                isApplyingSelection = false
            }
            if needsReload || selectedIDs(in: table) != new.selection {
                let rows = new.selection.isEmpty
                    ? IndexSet() : IndexSet(new.assets.indices.filter { new.selection.contains(new.assets[$0].id) })
                isApplyingSelection = true
                table.selectRowIndexes(rows, byExtendingSelection: false)
                isApplyingSelection = false
                // Moving through the viewer selects items that may be out of sight.
                if !needsReload, rows.count == 1, let row = rows.first { table.scrollRowToVisible(row) }
            }
            if isFirst {
                // Once the view has its size, carry on from what was selected in the grid.
                DispatchQueue.main.async { [weak table] in
                    guard let table else { return }
                    table.takeFreeFocus()
                    guard let first = table.selectedRowIndexes.first else { return }
                    let row = table.rect(ofRow: first)
                    table.scrollToVisible(row.insetBy(dx: 0, dy: min(0, (row.height - table.visibleRect.height) / 2)))
                }
            }
        }

        func open() { parent.onOpen() }

        @objc func doubleClicked() {
            // Not for the column headers or the empty space below the rows.
            if let table, table.clickedRow >= 0 { parent.onDoubleClick() }
        }

        func menu() -> NSMenu? { parent.onMenu() }

        private func selectedIDs(in table: NSTableView) -> Set<Asset.ID> {
            Set(table.selectedRowIndexes.compactMap { parent.assets.indices.contains($0) ? parent.assets[$0].id : nil })
        }

        // MARK: Rows

        func numberOfRows(in tableView: NSTableView) -> Int { parent.assets.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, let column = AssetColumn(rawValue: tableColumn.identifier.rawValue),
                  parent.assets.indices.contains(row) else { return nil }
            let asset = parent.assets[row]
            let cell = tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? AssetCell
                ?? AssetCell(column: column, identifier: tableColumn.identifier)
            cell.show(asset, column: column, library: parent.library)
            return cell
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            guard tableColumn?.identifier.rawValue == AssetColumn.filename.rawValue,
                  parent.assets.indices.contains(row) else { return nil }
            return parent.assets[row].filename
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isApplyingSelection, let table else { return }
            parent.selection = selectedIDs(in: table)
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let descriptor = tableView.sortDescriptors.first,
                  let column = descriptor.key.flatMap(AssetColumn.init) else { return }
            parent.sort = AssetSortOrder(column: column, ascending: descriptor.ascending)
        }

        // MARK: Header menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            for column in table?.tableColumns ?? [] {
                let item = NSMenuItem(title: column.title, action: #selector(toggleColumn), keyEquivalent: "")
                item.target = self
                item.representedObject = column
                item.state = column.isHidden ? .off : .on
                // Keep one column that always identifies the row.
                if column.identifier.rawValue == AssetColumn.filename.rawValue { item.action = nil }
                menu.addItem(item)
            }
        }

        @objc private func toggleColumn(_ item: NSMenuItem) {
            (item.representedObject as? NSTableColumn)?.isHidden.toggle()
        }
    }
}

private final class AssetCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let thumbnail: NSImageView?
    private var assetID: Asset.ID?
    private var task: Task<Void, Never>?

    init(column: AssetColumn, identifier: NSUserInterfaceItemIdentifier) {
        thumbnail = column == .filename ? NSImageView() : nil
        super.init(frame: .zero)
        self.identifier = identifier
        label.lineBreakMode = column == .filename ? .byTruncatingMiddle : .byTruncatingTail
        label.alignment = column.isNumeric ? .right : .left
        if column.isNumeric || column == .dateTaken {
            label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label

        var leading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2)
        if let thumbnail {
            thumbnail.translatesAutoresizingMaskIntoConstraints = false
            thumbnail.imageScaling = .scaleProportionallyDown
            thumbnail.setAccessibilityElement(false)
            addSubview(thumbnail)
            leading = label.leadingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: 8)
            NSLayoutConstraint.activate([
                thumbnail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                thumbnail.centerYAnchor.constraint(equalTo: centerYAnchor),
                thumbnail.widthAnchor.constraint(equalToConstant: 36),
                thumbnail.heightAnchor.constraint(equalToConstant: 28),
            ])
        }
        NSLayoutConstraint.activate([
            leading,
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ asset: Asset, column: AssetColumn, library: PhotosLibrary) {
        let text = column.text(asset)
        label.stringValue = text
        label.toolTip = text.isEmpty ? nil : text
        if column == .favorite { label.setAccessibilityLabel(asset.isFavorite ? "Favorite" : "") }

        guard let thumbnail, assetID != asset.id || thumbnail.image == nil else { return }
        assetID = asset.id
        task?.cancel()
        thumbnail.image = ImageLoader.cached(asset, .thumbnail)
        guard thumbnail.image == nil else { return }
        task = Task { [weak self] in
            // Skip rows that are only flying past during a fast scroll.
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            let image = await ImageLoader.image(asset, .thumbnail, in: library)
            guard let self, self.assetID == asset.id else { return }
            self.thumbnail?.image = image
        }
    }
}
