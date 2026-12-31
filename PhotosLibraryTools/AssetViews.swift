import AppKit

extension NSEvent {
    var isPlainSpace: Bool {
        charactersIgnoringModifiers == " " && modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
    }
}

/// Reports the space bar.
final class AssetTableView: NSTableView {
    var onSpace: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if !event.isPlainSpace { super.keyDown(with: event) } else if !event.isARepeat { onSpace?() }
    }
}

/// Selects ranges with Shift, and reports the space bar.
final class AssetCollectionView: NSCollectionView {
    var onSpace: (() -> Void)?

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
        if !event.isPlainSpace { super.keyDown(with: event) } else if !event.isARepeat { onSpace?() }
    }
}
