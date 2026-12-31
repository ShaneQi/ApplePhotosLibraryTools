import AVFoundation
import PhotosLibraryKit
import SwiftUI

/// The items to go through while one of them fills the window.
@MainActor @Observable
final class ViewerSession {
    private(set) var assets: [Asset]
    let library: PhotosLibrary
    private(set) var index: Int
    private let onMove: ((Asset) -> Void)?

    init(assets: [Asset], index: Int, library: PhotosLibrary, onMove: ((Asset) -> Void)? = nil) {
        self.assets = assets
        self.index = index
        self.library = library
        self.onMove = onMove
    }

    var current: Asset { assets[index] }

    func move(by offset: Int) {
        guard assets.indices.contains(index + offset) else { return }
        index += offset
        onMove?(current)
    }

    /// Takes out deleted items and shows the next one that is left. Returns false, and changes nothing, if
    /// none is left.
    func remove(_ ids: Set<Asset.ID>) -> Bool {
        let left = assets.filter { !ids.contains($0.id) }
        guard !left.isEmpty else { return false }
        let target = min(assets[..<index].count { !ids.contains($0.id) }, left.count - 1)
        // Never past the end of the list, whichever of the two is seen first.
        index = min(index, target)
        assets = left
        onMove?(current)
        return true
    }
}

/// One item filling the window. Shows what is on this Mac at once, then the full photo from iCloud when
/// it isn't here. Videos can be large, so those only download when played.
struct ViewerView: View {
    let session: ViewerSession
    let onDownload: () -> Void
    let onClose: () -> Void
    @State private var host = WindowHost()
    @State private var loaded: (id: Asset.ID, image: NSImage?)?
    @State private var download: (id: Asset.ID, state: Download)?
    @State private var player: AVPlayer?
    @State private var videoTask: Task<Void, Never>?

    private enum Download {
        case running(Double)
        case failed(String)
    }

    var body: some View {
        let asset = session.current
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                // Below the hidden title bar, which would take the clicks on the controls at the top.
                PlayerView(player: player)
            } else {
                still(asset).ignoresSafeArea()
            }
        }
        .overlay(alignment: .bottom) { if player == nil { caption(asset) } }
        .contentShape(.rect)
        .transaction { $0.animation = nil }
        .background(KeyMonitor(host: host, handle: handle))
        .task(id: asset.id) { await load(asset) }
        .onChange(of: asset.id) { stopPlaying() }
        .onDisappear { stopPlaying() }
    }

    private func still(_ asset: Asset) -> some View {
        ZStack {
            Color.clear
            if let image = (loaded?.id == asset.id ? loaded?.image : nil) ?? ImageLoader.bestCached(asset) {
                Image(nsImage: image).resizable().scaledToFit()
                    .accessibilityLabel(asset.filename)
            } else if loaded?.id == asset.id {
                Label("No preview on this Mac", systemImage: "photo").foregroundStyle(.gray)
            }
            if asset.kind.isVideo, videoTask == nil {
                Button { play() } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(.white, .black.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help("Play (Return)")
                .accessibilityLabel("Play")
            }
        }
    }

    private func caption(_ asset: Asset) -> some View {
        HStack(spacing: 12) {
            if asset.kind.isVideo { DurationBadge(asset: asset) }
            Text(asset.filename)
            if let date = asset.dateTaken { Text(date.formatted(date: .abbreviated, time: .shortened)) }
            if session.assets.count > 1 {
                Text("\((session.index + 1).formatted()) of \(session.assets.count.formatted())").foregroundStyle(.white.opacity(0.7))
            }
            if let download, download.id == asset.id {
                switch download.state {
                case .running(let progress):
                    ProgressView(value: progress).frame(width: 80).tint(.white)
                    Text("Downloading").foregroundStyle(.white.opacity(0.7))
                case .failed(let reason):
                    Label("Couldn’t download", systemImage: "exclamationmark.icloud").foregroundStyle(.orange).help(reason)
                }
            }
        }
        .lineLimit(1)
        .monospacedDigit()
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.black.opacity(0.55), in: .capsule)
        .padding(16)
    }

    // MARK: - Keys

    /// Uses every plain key, so that none reaches the list behind.
    private func handle(_ event: NSEvent) -> Bool {
        switch event.specialKey {
        case .leftArrow, .upArrow: session.move(by: -1)
        case .rightArrow, .downArrow: session.move(by: 1)
        case .carriageReturn, .enter: if session.current.kind.isVideo, !event.isARepeat { togglePlaying() }
        default:
            let isEscape = event.keyCode == 53
            if isEscape || event.isPlainSpace, !event.isARepeat { onClose() }
        }
        return true
    }

    // MARK: - Pictures

    private func load(_ asset: Asset) async {
        let library = session.library
        let isHere = library.fullURL(for: asset) != nil
        if let ready = ImageLoader.cachedFull(asset) {
            loaded = (asset.id, ready)
        } else {
            let quick = await ImageLoader.image(asset, .largeTile, in: library)
            guard !Task.isCancelled else { return }
            loaded = (asset.id, quick)
            // Only once the user stops here for a moment. A download waits a little longer.
            try? await Task.sleep(for: .milliseconds(isHere || asset.kind.isVideo ? 80 : 300))
            guard !Task.isCancelled else { return }
            if isHere || asset.kind.isVideo {
                let full = await ImageLoader.image(asset, .full, in: library)
                guard !Task.isCancelled else { return }
                loaded = (asset.id, full)
            } else {
                await downloadPhoto(asset)
            }
        }
        for (offset, size) in [(1, ImageLoader.Size.largeTile), (-1, .largeTile), (1, .full), (2, .largeTile), (-1, .full)] {
            let index = session.index + offset
            guard !Task.isCancelled else { return }
            guard session.assets.indices.contains(index) else { continue }
            let neighbor = session.assets[index]
            if size == .full, library.fullURL(for: neighbor) == nil { continue }
            _ = await ImageLoader.image(neighbor, size, in: library)
        }
    }

    private func downloadPhoto(_ asset: Asset) async {
        download = (asset.id, .running(0))
        do {
            let image = try await ImageLoader.download(asset, in: session.library) { showProgress($0, for: asset) }
            guard !Task.isCancelled else { return }
            loaded = (asset.id, image)
            download = nil
            onDownload()
        } catch {
            if !Task.isCancelled { download = (asset.id, .failed(error.localizedDescription)) }
        }
    }

    private func showProgress(_ progress: Double, for asset: Asset) {
        // Progress can still arrive after the end, or for an item the user has left.
        if let download, download.id == asset.id, case .running = download.state { self.download = (asset.id, .running(progress)) }
    }

    // MARK: - Videos

    private func togglePlaying() {
        guard let player else { return play() }
        if player.timeControlStatus == .paused { player.play() } else { player.pause() }
    }

    private func play() {
        guard videoTask == nil else { return }
        let asset = session.current
        if let url = session.library.fullURL(for: asset) {
            start(AVPlayerItem(url: url))
            return
        }
        download = (asset.id, .running(0))
        videoTask = Task {
            do {
                let item = try await SystemPhotos.playerItem(for: asset, in: session.library) { showProgress($0, for: asset) }
                guard !Task.isCancelled else { return }
                download = nil
                start(item)
            } catch {
                guard !Task.isCancelled else { return }
                download = (asset.id, .failed(error.localizedDescription))
            }
            videoTask = nil
        }
    }

    private func start(_ item: AVPlayerItem) {
        player = AVPlayer(playerItem: item)
        player?.play()
    }

    private func stopPlaying() {
        videoTask?.cancel()
        videoTask = nil
        player?.pause()
        player = nil
    }
}
