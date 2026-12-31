import AVKit
import PhotosLibraryKit
import SwiftUI

struct ReviewView: View {
    @Bindable var session: ReviewSession
    @AppStorage("reviewTileSize") private var tileSize = 220.0
    @State private var window: NSWindow?
    @State private var confirmsDone = false
    @State private var confirmsCancel = false
    @State private var player: AVPlayer?
    /// Whether this view made the window full screen, and so should undo it.
    @State private var madeFullScreen = false

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            if session.isFullScreen {
                ReviewSingleView(session: session, player: player)
            } else {
                ReviewGrid(session: session, tileSize: tileSize)
            }
        }
        .background(KeyMonitor(window: $window, handle: handle))
        .onChange(of: session.index) { stopPlaying() }
        .onChange(of: session.isFullScreen) {
            stopPlaying()
            updateWindow()
        }
        .onDisappear {
            stopPlaying()
            if madeFullScreen, let window, window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        }
        .confirmationDialog(doneTitle, isPresented: $confirmsDone) {
            let rejected = session.decisions.rejected.count, undecided = session.decisions.undecided.count
            if rejected > 0 {
                Button(undecided > 0 ? "Delete \(rejected) Marked" : "Delete \(rejected)", role: .destructive) {
                    session.finish(deletingUndecided: false)
                }
            } else {
                Button("Finish Without Deleting") { session.finish(deletingUndecided: false) }
            }
            if undecided > 0 {
                Button("Delete \(rejected + undecided), Including Undecided", role: .destructive) {
                    session.finish(deletingUndecided: true)
                }
            }
            Button("Keep Reviewing", role: .cancel) {}
        } message: {
            Text(doneMessage)
        }
        .confirmationDialog("Leave Without Deleting Anything?", isPresented: $confirmsCancel) {
            Button("Discard Decisions", role: .destructive) { session.cancel() }
            Button("Keep Reviewing", role: .cancel) {}
        } message: {
            Text("Your keep and delete marks will be lost.")
        }
        .alert(session.message?.title ?? "", isPresented: Binding(
            get: { session.message != nil }, set: { if !$0 { session.dismissMessage() } })
        ) {
            Button("OK") {}
        } message: {
            Text(session.message?.text ?? "")
        }
    }

    // MARK: - Bar

    private var bar: some View {
        HStack(spacing: 12) {
            Button("Cancel") { cancel() }
                .help("Leave review mode without deleting anything")
            Picker("View", selection: $session.isFullScreen) {
                Label("Grid", systemImage: "square.grid.2x2").tag(false)
                Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Switch views (Return or Escape)")
            if !session.isFullScreen {
                Slider(value: $tileSize, in: 100...600) {
                    Text("Tile size")
                } minimumValueLabel: {
                    Image(systemName: "photo").imageScale(.small)
                } maximumValueLabel: {
                    Image(systemName: "photo").imageScale(.large)
                }
                .labelsHidden()
                .frame(width: 180)
                .help("Tile size (− and +)")
            }
            Spacer(minLength: 0)
            status
            Spacer(minLength: 0)
            if session.isDeleting { ProgressView().controlSize(.small) }
            Button("Done") { done() }
                .buttonStyle(.borderedProminent)
                .disabled(session.isDeleting)
                .help("Delete the items marked for deletion")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var status: some View {
        let decisions = session.decisions
        return VStack(spacing: 2) {
            HStack(spacing: 10) {
                Text("\(session.index + 1) of \(session.assets.count)")
                Label("\(decisions.kept.count)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    .accessibilityLabel("\(decisions.kept.count) to keep")
                Label("\(decisions.rejected.count)", systemImage: "trash.circle.fill").foregroundStyle(.red)
                    .accessibilityLabel("\(decisions.rejected.count) to delete")
                Text("\(decisions.undecided.count) undecided").foregroundStyle(.secondary)
            }
            .monospacedDigit()
            Group {
                if !session.canDelete {
                    Text("Not the System Photo Library, so nothing can be deleted").foregroundStyle(.orange)
                } else if session.skippedCount > 0 {
                    Text("\(session.skippedCount) left out: already deleted, or not in your library")
                        .foregroundStyle(.secondary)
                } else {
                    Text(session.isFullScreen ? "↑ keep   ↓ delete   ←→ move   U undecided   Esc grid"
                                              : "K keep   D delete   U undecided   ↩ full screen")
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.caption)
        }
        .lineLimit(1)
    }

    // MARK: - Ending

    private func done() {
        // With every item decided and none shared, the confirmation macOS shows is enough.
        if session.decisions.undecided.isEmpty && sharedCount == 0 {
            session.finish(deletingUndecided: false)
        } else {
            confirmsDone = true
        }
    }

    private func cancel() {
        guard !session.isDeleting else { return }
        if session.decisions.isEmpty { session.cancel() } else { confirmsCancel = true }
    }

    /// How many Shared Library items Done could delete.
    private var sharedCount: Int {
        (session.decisions.rejected + session.decisions.undecided).count { $0.source == .sharedLibrary }
    }

    private var doneTitle: String {
        let count = session.decisions.rejected.count
        switch count {
        case 0: return "No Items Are Marked for Deletion"
        case 1: return "Delete 1 Item?"
        default: return "Delete \(count) Items?"
        }
    }

    private var doneMessage: String {
        let decisions = session.decisions
        var parts: [String] = []
        if !decisions.undecided.isEmpty {
            parts.append("Undecided: \(decisions.undecided.count). These stay in Photos unless you include them.")
        }
        let shared = decisions.rejected.count { $0.source == .sharedLibrary }
        let sharedUndecided = sharedCount - shared
        if shared > 0 {
            parts.append("Shared Library items among the marked: \(shared). They will be deleted for everyone in it.")
        }
        if sharedUndecided > 0 {
            parts.append("Shared Library items among the undecided: \(sharedUndecided). If included, they will be deleted for everyone in it.")
        }
        parts.append("Deleted items go to Recently Deleted in Photos.")
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Keys

    /// Returns whether the key was used.
    private func handle(_ event: NSEvent) -> Bool {
        guard !session.isDeleting else { return false }
        switch event.specialKey {
        case .leftArrow: session.move(by: -1)
        case .rightArrow: session.move(by: 1)
        case .upArrow: session.isFullScreen ? session.decide(.keep) : session.move(by: -session.columns)
        case .downArrow: session.isFullScreen ? session.decide(.delete) : session.move(by: session.columns)
        case .carriageReturn, .enter: session.isFullScreen.toggle()
        default:
            if event.keyCode == 53 { // Escape
                if session.isFullScreen { session.isFullScreen = false } else { cancel() }
                return true
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "k": session.decide(.keep)
            case "d": session.decide(.delete)
            case "u": session.decide(nil)
            case " ": if session.isFullScreen { togglePlaying() } else { session.isFullScreen = true }
            case "-": tileSize = max(100, tileSize / 1.25)
            case "=", "+": tileSize = min(600, tileSize * 1.25)
            default: return false
            }
        }
        return true
    }

    // MARK: - Full screen and playback

    private func updateWindow() {
        guard let window else { return }
        let isFull = window.styleMask.contains(.fullScreen)
        if session.isFullScreen, !isFull {
            madeFullScreen = true
            window.toggleFullScreen(nil)
        } else if !session.isFullScreen, isFull, madeFullScreen {
            madeFullScreen = false
            window.toggleFullScreen(nil)
        }
    }

    private func togglePlaying() {
        if let player {
            if player.timeControlStatus == .paused { player.play() } else { player.pause() }
        } else if session.current.kind.isVideo, let url = session.library.videoURL(for: session.current) {
            player = AVPlayer(url: url)
            player?.play()
        }
    }

    private func stopPlaying() {
        player?.pause()
        player = nil
    }
}

// MARK: - Grid

private struct ReviewGrid: View {
    let session: ReviewSession
    let tileSize: Double
    @State private var width = 0.0
    private static let spacing = 12.0

    var body: some View {
        let columns = max(1, Int((width - Self.spacing) / (tileSize + Self.spacing)))
        ScrollViewReader { scroll in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: columns),
                          spacing: Self.spacing) {
                    ForEach(Array(session.assets.enumerated()), id: \.element.id) { index, asset in
                        ReviewTile(asset: asset, session: session, isCurrent: session.index == index,
                                   isLarge: tileSize > 240)
                            .frame(height: tileSize)
                            // Two clicks open it; the first one selects without waiting to see if there is another.
                            .onTapGesture(count: 2) { session.isFullScreen = true }
                            .simultaneousGesture(TapGesture().onEnded { session.select(index) })
                            .id(asset.id)
                    }
                }
                .padding(Self.spacing)
            }
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
            .onChange(of: columns, initial: true) { session.columns = columns }
            .onChange(of: session.index) { scroll.scrollTo(session.current.id) }
            .onChange(of: tileSize) { scroll.scrollTo(session.current.id) }
            .onAppear { scroll.scrollTo(session.current.id, anchor: .center) }
        }
    }
}

private struct ReviewTile: View {
    let asset: Asset
    let session: ReviewSession
    let isCurrent: Bool
    let isLarge: Bool
    @State private var loaded: (size: ImageLoader.Size, image: NSImage?)?
    @State private var isHovering = false

    private var size: ImageLoader.Size { isLarge ? .largeTile : .tile }

    var body: some View {
        let decision = session.decisions[asset.id]
        ZStack {
            if let image = loaded?.image ?? ImageLoader.cached(asset, size) {
                Image(nsImage: image).resizable().scaledToFit()
                    .opacity(decision == .delete ? 0.35 : 1)
            } else if loaded != nil {
                Label("No preview", systemImage: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(6)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 3)
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 6) {
                if asset.kind.isVideo { DurationBadge(asset: asset) }
                Spacer(minLength: 0)
                if isHovering || isCurrent || decision == .keep {
                    DecisionButton(decision: .keep, asset: asset, session: session)
                }
                if isHovering || isCurrent || decision == .delete {
                    DecisionButton(decision: .delete, asset: asset, session: session)
                }
            }
            .padding(10)
        }
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .help(asset.filename)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(asset.filename)
        .task(id: isLarge) {
            let image = await ImageLoader.image(asset, size, in: session.library)
            if !Task.isCancelled { loaded = (size, image) }
        }
    }
}

private struct DurationBadge: View {
    let asset: Asset

    var body: some View {
        Label(asset.durationText ?? "Video", systemImage: "play.fill")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.black.opacity(0.6), in: .capsule)
    }
}

private struct DecisionButton: View {
    let decision: ReviewDecisions.Decision
    let asset: Asset
    let session: ReviewSession
    var size = 24.0

    var body: some View {
        let isOn = session.decisions[asset.id] == decision
        let isKeep = decision == .keep
        Button { session.toggle(decision, for: asset) } label: {
            Image(systemName: isKeep ? "checkmark" : "trash")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(isOn ? (isKeep ? Color.green : .red) : .black.opacity(0.55), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(isKeep ? "Keep" : "Delete")
        .accessibilityLabel(isKeep ? "Keep" : "Delete")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Full screen

private struct ReviewSingleView: View {
    let session: ReviewSession
    let player: AVPlayer?
    @State private var loaded: (id: Asset.ID, image: NSImage?)?

    var body: some View {
        let asset = session.current
        let decision = session.decisions[asset.id]
        ZStack {
            Color.black
            if let player {
                VideoPlayer(player: player)
            } else if let image = (loaded?.id == asset.id ? loaded?.image : nil) ?? ImageLoader.bestCached(asset) {
                Image(nsImage: image).resizable().scaledToFit()
                    .accessibilityLabel(asset.filename)
            } else if loaded?.id == asset.id {
                Label("No preview on this Mac", systemImage: "photo").foregroundStyle(.gray)
            }
        }
        .overlay(alignment: .top) {
            if let decision {
                Label(decision == .keep ? "Keep" : "Delete", systemImage: decision == .keep ? "checkmark" : "trash")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(decision == .keep ? .green : .red, in: .capsule)
                    .padding(16)
            }
        }
        .overlay(alignment: .bottom) {
            if player == nil {
                HStack(spacing: 12) {
                    if asset.kind.isVideo {
                        DurationBadge(asset: asset)
                        Text(session.library.videoURL(for: asset) == nil ? "Video isn’t on this Mac" : "Space to play")
                    }
                    Text(asset.filename)
                    if let date = asset.dateTaken { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                    if asset.source == .sharedLibrary { Label("Shared Library", systemImage: "person.2.fill") }
                    DecisionButton(decision: .keep, asset: asset, session: session, size: 32)
                    DecisionButton(decision: .delete, asset: asset, session: session, size: 32)
                }
                .lineLimit(1)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.55), in: .capsule)
                .padding(16)
            }
        }
        .transaction { $0.animation = nil }
        .task(id: asset.id) { await load(asset) }
    }

    /// Shows something at once, sharpens it when the user stops for a moment, then gets the neighbors ready.
    private func load(_ asset: Asset) async {
        if ImageLoader.cached(asset, .full) == nil {
            let quick = await ImageLoader.image(asset, .largeTile, in: session.library)
            guard !Task.isCancelled else { return }
            if quick != nil { loaded = (asset.id, quick) }
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
        }
        let full = await ImageLoader.image(asset, .full, in: session.library)
        guard !Task.isCancelled else { return }
        loaded = (asset.id, full)

        let index = session.index
        for (offset, size) in [(1, ImageLoader.Size.full), (2, .full), (-1, .full), (3, .largeTile), (4, .largeTile),
                               (-2, .largeTile)] where session.assets.indices.contains(index + offset) {
            guard !Task.isCancelled else { return }
            _ = await ImageLoader.image(session.assets[index + offset], size, in: session.library)
        }
    }
}

// MARK: - Keyboard

/// Sees key presses before the focused control does, so the arrows work whatever was clicked last.
private struct KeyMonitor: NSViewRepresentable {
    @Binding var window: NSWindow?
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handle = handle
        view.onWindow = { window = $0 }
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: NSView {
        var handle: ((NSEvent) -> Bool)?
        var onWindow: ((NSWindow?) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            DispatchQueue.main.async { [weak self] in self?.onWindow?(window) }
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
