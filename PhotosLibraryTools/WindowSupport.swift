import SwiftUI

// MARK: - Dialogs

/// Shows alerts on a view's window. SwiftUI's own dialogs keep the text from the first time they were
/// shown, which could announce the wrong number of deletions.
@MainActor
final class WindowHost {
    struct Button {
        let title: String
        var isDestructive = false
        var isCancel = false
    }

    weak var window: NSWindow?

    /// Returns the index of the button pressed, or nil if the alert couldn't be shown.
    @discardableResult
    func ask(_ title: String, _ text: String, buttons: [Button]) async -> Int? {
        guard let window, window.attachedSheet == nil else { return nil }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        for button in buttons {
            let added = alert.addButton(withTitle: button.title)
            if button.isDestructive {
                added.hasDestructiveAction = true
                added.keyEquivalent = "" // Return shouldn't delete.
            }
            if button.isCancel { added.keyEquivalent = "\u{1b}" }
        }
        let response = await alert.beginSheetModal(for: window)
        return response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
}

// MARK: - Keyboard

/// Sees key presses before the focused control does, so the arrows work whatever was clicked last.
struct KeyMonitor: NSViewRepresentable {
    let host: WindowHost
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView(host: host) }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handle = handle
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: NSView {
        var handle: ((NSEvent) -> Bool)?
        private let host: WindowHost
        private var monitor: Any?

        init(host: WindowHost) {
            self.host = host
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            host.window = window
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.used(event) ?? false } ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func used(_ event: NSEvent) -> Bool {
            // Leaves dialogs, menu shortcuts and other windows alone.
            guard let window, event.window === window, window.attachedSheet == nil,
                  event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return false }
            return handle?(event) ?? false
        }
    }
}
