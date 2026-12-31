import AVFoundation
import PhotosLibraryKit
import SwiftUI

struct ReviewView: View {
    @Bindable var session: ReviewSession
    /// Right-clicking the item that fills the window.
    let onMenu: () -> NSMenu?
    @AppStorage("reviewTileSize") private var tileSize = 220.0
    @State private var host = WindowHost()
    @State private var confirmsCancel = false
    @State private var player: AVPlayer?

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            if session.showsSingle {
                ReviewSingleView(session: session, player: player)
                    .background(RightClickMenu(make: onMenu))
            } else {
                ReviewGrid(session: session, tileSize: tileSize)
            }
        }
        .background(KeyMonitor(host: host, handle: handle))
        .onChange(of: session.index) { stopPlaying() }
        .onChange(of: session.showsSingle) { stopPlaying() }
        .onDisappear { stopPlaying() }
        .confirmationDialog("Leave Without Deleting Anything?", isPresented: $confirmsCancel) {
            Button("Discard Marks", role: .destructive) { session.cancel() }
            Button("Keep Reviewing", role: .cancel) {}
        } message: {
            Text("Your keep marks will be lost.")
        }
        .onChange(of: session.message?.title) {
            guard let message = session.message else { return }
            Task {
                await host.ask(message.title, message.text, buttons: [.init(title: "OK")])
                session.dismissMessage()
            }
        }
    }

    // MARK: - Bar

    private var bar: some View {
        HStack(spacing: 12) {
            Button("Cancel") { cancel() }
                .help("Leave review mode without deleting anything")
            Picker("View", selection: $session.showsSingle) {
                Label("Grid", systemImage: "square.grid.2x2").tag(false)
                Label("Single", systemImage: "photo").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Switch views (Space)")
            if !session.showsSingle {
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
            downloadStatus
            if session.isDeleting { ProgressView().controlSize(.small) }
            Button("Done") { done() }
                .buttonStyle(.borderedProminent)
                .disabled(session.isDeleting)
                .help("Delete everything that isn’t marked as keep")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var downloadStatus: some View {
        let downloads = session.downloads
        if downloads.isRunning {
            let left = downloads.states.count - downloads.failedCount
            Label("\(downloads.total - left) of \(downloads.total)", systemImage: "icloud.and.arrow.down")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
                .help("Downloading the full versions that aren’t on this Mac")
                .accessibilityLabel("Downloaded \(downloads.total - left) of \(downloads.total)")
        } else if !downloads.states.isEmpty {
            Label("\(downloads.states.count)", systemImage: "exclamationmark.icloud")
                .monospacedDigit()
                .foregroundStyle(.orange)
                .fixedSize()
                .help("Not downloaded: \(downloads.states.count). \(downloads.problem ?? "Start the review again to retry.")")
                .accessibilityLabel("\(downloads.states.count) not downloaded")
        }
    }

    private var status: some View {
        let decisions = session.decisions
        return VStack(spacing: 2) {
            HStack(spacing: 10) {
                Text("\(session.index + 1) of \(session.assets.count)")
                Label("\(decisions.kept.count)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    .accessibilityLabel("\(decisions.kept.count) to keep")
                Text("\(decisions.unkept.count) not kept").foregroundStyle(.secondary)
            }
            .monospacedDigit()
            Group {
                if !session.canDelete {
                    Text("Not the System Photo Library, so nothing can be deleted").foregroundStyle(.orange)
                } else if session.skippedCount > 0 {
                    Text("\(session.skippedCount) left out: already deleted, or not in your library")
                        .foregroundStyle(.secondary)
                } else {
                    Text(session.showsSingle ? "↑ keep   ↓ reset   ←→ move   Space grid"
                                              : "K keep   U reset   Space single")
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.caption)
        }
        .lineLimit(1)
    }

    // MARK: - Ending

    private func done() {
        // Always asks: items the user never looked at are deleted too.
        let unkept = session.decisions.unkept
        let finish = unkept.isEmpty
            ? WindowHost.Button(title: "Finish Without Deleting")
            : .init(title: session.decisions.isEmpty ? "Delete All" : "Delete All but Kept", isDestructive: true)
        Task {
            let choice = await host.ask(doneTitle, doneMessage, buttons: [finish, .init(title: "Keep Reviewing", isCancel: true)])
            if choice == 0 { session.finish(deleting: unkept) }
        }
    }

    private func cancel() {
        guard !session.isDeleting else { return }
        if session.decisions.isEmpty { session.cancel() } else { confirmsCancel = true }
    }

    private var doneTitle: String {
        let decisions = session.decisions
        let count = decisions.unkept.count
        if count == 0 { return "Everything Is Marked as Keep" }
        if decisions.isEmpty { return count == 1 ? "Delete the Only Item?" : "Delete All \(count) Items?" }
        return "Delete \(count) of \(decisions.assets.count) Items?"
    }

    private var doneMessage: String {
        let decisions = session.decisions
        guard !decisions.unkept.isEmpty else { return "There is nothing to delete." }
        var parts = [decisions.isEmpty ? "Nothing is marked as keep."
                                       : "Marked as keep: \(decisions.kept.count). Everything else in this review will be deleted."]
        let shared = decisions.unkept.count { $0.source == .sharedLibrary }
        if shared > 0 {
            parts.append("Shared Library items among the deleted: \(shared). They will be deleted for everyone in it.")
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
        case .upArrow: session.showsSingle ? session.setKept(true) : session.move(by: -session.columns)
        case .downArrow: session.showsSingle ? session.setKept(false) : session.move(by: session.columns)
        case .carriageReturn, .enter:
            if session.showsSingle, session.current.kind.isVideo { togglePlaying() } else { session.showsSingle.toggle() }
        default:
            if event.keyCode == 53 { // Escape
                if session.showsSingle { session.showsSingle = false } else { cancel() }
                return true
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "k": session.setKept(true)
            case "u": session.setKept(false)
            case " ": if !event.isARepeat { session.showsSingle.toggle() }
            case "-": tileSize = max(100, tileSize / 1.25)
            case "=", "+": tileSize = min(600, tileSize * 1.25)
            default: return false
            }
        }
        return true
    }

    // MARK: - Playback

    private func togglePlaying() {
        if let player {
            if player.timeControlStatus == .paused { player.play() } else { player.pause() }
        } else if session.current.kind.isVideo, let video = session.video(for: session.current) {
            player = AVPlayer(playerItem: AVPlayerItem(asset: video))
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
                            .onTapGesture(count: 2) { session.showsSingle = true }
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
        let isKept = session.decisions.isKept(asset.id)
        ZStack {
            if let image = loaded?.image ?? ImageLoader.cached(asset, size) {
                Image(nsImage: image).resizable().scaledToFit()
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
                if isHovering || isCurrent || isKept { KeepButton(asset: asset, session: session) }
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

struct DurationBadge: View {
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

private struct KeepButton: View {
    let asset: Asset
    let session: ReviewSession
    var size = 24.0

    var body: some View {
        let isKept = session.decisions.isKept(asset.id)
        Button { session.setKept(!isKept, for: asset) } label: {
            Image(systemName: "checkmark")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(isKept ? .green : .black.opacity(0.55), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(isKept ? "Reset" : "Keep")
        .accessibilityLabel("Keep")
        .accessibilityAddTraits(isKept ? .isSelected : [])
    }
}

// MARK: - Single item

private struct ReviewSingleView: View {
    let session: ReviewSession
    let player: AVPlayer?
    @State private var loaded: (id: Asset.ID, image: NSImage?)?

    var body: some View {
        let asset = session.current
        ZStack {
            Color.black
            if let player {
                PlayerView(player: player)
            } else if let image = (loaded?.id == asset.id ? loaded?.image : nil) ?? ImageLoader.bestCached(asset) {
                Image(nsImage: image).resizable().scaledToFit()
                    .accessibilityLabel(asset.filename)
            } else if loaded?.id == asset.id {
                Label("No preview on this Mac", systemImage: "photo").foregroundStyle(.gray)
            }
        }
        .overlay(alignment: .top) {
            if session.decisions.isKept(asset.id) {
                Label("Keep", systemImage: "checkmark")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(.green, in: .capsule)
                    .padding(16)
            }
        }
        .overlay(alignment: .bottom) {
            if player == nil {
                HStack(spacing: 12) {
                    if asset.kind.isVideo {
                        DurationBadge(asset: asset)
                        if session.video(for: asset) != nil { Text("Return to play") }
                    }
                    downloadState(asset)
                    Text(asset.filename)
                    if let date = asset.dateTaken { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                    if asset.source == .sharedLibrary { Label("Shared Library", systemImage: "person.2.fill") }
                    KeepButton(asset: asset, session: session, size: 32)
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
        // Again once the full version is here.
        .task(id: [asset.id, session.downloads.states[asset.id] == nil ? "here" : "missing"]) { await load(asset) }
    }

    @ViewBuilder private func downloadState(_ asset: Asset) -> some View {
        switch session.downloads.states[asset.id] {
        case .waiting where session.downloads.problem == nil:
            Label("Waiting to download", systemImage: "icloud.and.arrow.down").foregroundStyle(.white.opacity(0.7))
        case .running(let progress):
            ProgressView(value: progress).frame(width: 80).tint(.white)
            Text("Downloading").foregroundStyle(.white.opacity(0.7))
        case .failed(let reason):
            Label("Couldn’t download", systemImage: "exclamationmark.icloud").foregroundStyle(.orange).help(reason)
        case .waiting:
            Label("Not downloaded", systemImage: "exclamationmark.icloud").foregroundStyle(.orange)
                .help(session.downloads.problem ?? "")
        case nil:
            if asset.kind.isVideo, session.video(for: asset) == nil { Text("Video isn’t on this Mac") }
        }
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
