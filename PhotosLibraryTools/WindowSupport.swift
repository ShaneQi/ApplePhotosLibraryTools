import AVKit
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
    /// Whether to report the keys pressed with Command, before the menu bar gets them, instead of the others.
    var takesCommands = false
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView(host: host, takesCommands: takesCommands) }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handle = handle
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: NSView {
        var handle: ((NSEvent) -> Bool)?
        private let host: WindowHost
        private let takesCommands: Bool
        private var monitor: Any?

        init(host: WindowHost, takesCommands: Bool) {
            self.host = host
            self.takesCommands = takesCommands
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
                  takesCommands ? event.modifierFlags.contains(.command)
                      : event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return false }
            return handle?(event) ?? false
        }
    }
}

// MARK: - Right-clicks

/// Opens a menu for right-clicks anywhere in the view's area, whatever is on top. A video player would
/// otherwise keep them.
struct RightClickMenu: NSViewRepresentable {
    let make: () -> NSMenu?

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.make = make
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: NSView {
        var make: (() -> NSMenu?)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.used(event) ?? false } ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func used(_ event: NSEvent) -> Bool {
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                  let window, event.window === window, window.attachedSheet == nil,
                  bounds.contains(convert(event.locationInWindow, from: nil)), let menu = make?() else { return false }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return true
        }
    }
}

// MARK: - Video

/// SwiftUI's own `VideoPlayer` crashes the app as soon as it shows.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
}
