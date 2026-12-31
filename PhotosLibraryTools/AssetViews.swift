import AppKit

extension NSEvent {
    var isPlainSpace: Bool {
        charactersIgnoringModifiers == " " && modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
    }
}

extension NSView {
    /// Takes the keyboard, unless something else has it, such as the search field.
    func takeFreeFocus() {
        if let window, window.firstResponder === window { window.makeFirstResponder(self) }
    }
}

/// Reports the space bar, double-clicks and right-clicks.
final class AssetTableView: NSTableView {
    /// The space bar or a double-click.
    var onOpen: (() -> Void)?
    /// Makes the menu for the selected items.
    var onMenu: (() -> NSMenu?)?

    override func keyDown(with event: NSEvent) {
        if !event.isPlainSpace { super.keyDown(with: event) } else if !event.isARepeat { onOpen?() }
    }

    /// Selects the item first if it isn't yet, as Photos does.
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        window?.makeFirstResponder(self)
        return onMenu?()
    }
}

/// Selects ranges with Shift, moves across rows with the arrow keys, and reports the space bar,
/// double-clicks and right-clicks.
final class AssetCollectionView: NSCollectionView {
    /// The space bar or a double-click.
    var onOpen: (() -> Void)?
    /// Makes the menu for the selected items.
    var onMenu: (() -> NSMenu?)?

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
            if event.clickCount == 2, modifiers.isEmpty, clicked != nil { onOpen?() }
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
        if event.isPlainSpace {
            if !event.isARepeat { onOpen?() }
        } else if !moveAcrossRows(event) {
            super.keyDown(with: event)
        }
    }

    /// Selects the item first if it isn't yet, as Photos does.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let clicked = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        if !selectionIndexPaths.contains(clicked) {
            anchor = clicked.item
            selectionIndexPaths = [clicked]
            // Setting the selection doesn't tell the delegate.
            delegate?.collectionView?(self, didSelectItemsAt: [clicked])
        }
        window?.makeFirstResponder(self)
        return onMenu?()
    }

    /// Left and right go on to the row before or after. On its own, `NSCollectionView` stops at the row's end.
    private func moveAcrossRows(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
              selectionIndexPaths.count == 1, let current = selectionIndexPaths.first else { return false }
        let target: Int
        switch event.specialKey {
        case .leftArrow: target = current.item - 1
        case .rightArrow: target = current.item + 1
        default: return false
        }
        guard (0..<numberOfItems(inSection: 0)).contains(target) else { return true }
        let selection: Set = [IndexPath(item: target, section: 0)]
        selectionIndexPaths = selection
        scrollToItems(at: selection, scrollPosition: .nearestHorizontalEdge)
        // Setting the selection doesn't tell the delegate.
        delegate?.collectionView?(self, didSelectItemsAt: selection)
        return true
    }
}
