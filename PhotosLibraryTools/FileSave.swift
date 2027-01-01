import AppKit
import PhotosLibraryKit
import SwiftUI

/// Saves the original or the finished edited files of items one after another, exactly as Photos has them.
/// Downloads them first if needed.
@MainActor @Observable
final class FileSave: Identifiable {
    enum State {
        case starting
        case downloading(Double)
        case writing(Int64)
        /// With why the items that couldn't be saved failed, if any.
        case ended([URL], problem: String?)
    }

    let assets: [Asset]
    let version: SystemPhotos.FileVersion
    private(set) var state = State.starting
    /// Which of the items is being saved.
    private(set) var index = 0
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        switch state {
        case .starting, .downloading, .writing: true
        case .ended: false
        }
    }

    init(assets: [Asset], version: SystemPhotos.FileVersion) {
        self.assets = assets
        self.version = version
    }

    /// `onEnd` gets whether it was cancelled.
    func start(from library: PhotosLibrary, to folder: URL, onEnd: @escaping (Bool) -> Void) {
        task = Task {
            // A large file can take hours, so the Mac shouldn't go to sleep meanwhile.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Saving files")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            var files: [URL] = []
            var failed: [Asset] = []
            var problem: String?
            for (index, asset) in assets.enumerated() {
                self.index = index
                state = .starting
                do {
                    files += try await SystemPhotos.saveFiles(version, of: asset, in: library, to: folder) { progress in
                        // Progress can still arrive after the end.
                        if self.index == index { self.update(progress) }
                    }
                } catch {
                    if Task.isCancelled { return onEnd(true) }
                    failed.append(asset)
                    problem = problem ?? error.localizedDescription
                    if case CocoaError.fileWriteOutOfSpace = error {
                        // The rest wouldn't fit either.
                        failed += assets[(index + 1)...]
                        problem = error.localizedDescription
                        break
                    }
                }
            }
            state = .ended(files, problem: problem.map { Self.describe(failed, of: assets.count, version, $0) })
            onEnd(false)
        }
    }

    private static func describe(_ failed: [Asset], of count: Int, _ version: SystemPhotos.FileVersion, _ problem: String) -> String {
        let names = failed.prefix(3).map(\.filename).joined(separator: ", ") + (failed.count > 3 ? " and others" : "")
        return count == 1 ? "Couldn’t save the \(version.name) of \(names). \(problem)"
            : "Couldn’t save \(failed.count.formatted()) of \(count.formatted()) items: \(names). \(problem)"
    }

    /// Returns once the unfinished files are gone.
    func cancel() async {
        task?.cancel()
        await task?.value
    }

    private func update(_ progress: SystemPhotos.SaveProgress) {
        // Progress can still arrive after the end.
        guard isRunning else { return }
        switch progress {
        case .downloading(let value):
            if case .writing = state { return }
            state = .downloading(value)
        case .writing(let bytes): state = .writing(bytes)
        }
    }
}

/// Shows the files being saved, below whatever else the window shows.
struct FileSaves: View {
    let model: LibraryModel

    var body: some View {
        if !model.saves.isEmpty {
            VStack(spacing: 0) {
                Divider()
                ForEach(model.saves) { save in
                    HStack(spacing: 10) {
                        row(save)
                        Button(save.isRunning ? "Cancel" : "Dismiss", systemImage: "xmark.circle.fill") { model.remove(save) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help(save.isRunning ? "Stop saving this file" : "Dismiss")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                }
            }
            .background(.bar)
        }
    }

    @ViewBuilder private func row(_ save: FileSave) -> some View {
        let name = save.assets[save.index].filename
        let what = "the \(save.version.name) of \(name)"
            + (save.assets.count > 1 ? " (\((save.index + 1).formatted()) of \(save.assets.count.formatted()))" : "")
        switch save.state {
        case .starting:
            Text("Preparing \(what)…").lineLimit(1)
            Spacer()
            ProgressView().controlSize(.small)
        case .downloading(let value):
            Text("Downloading \(what)…").lineLimit(1)
            Spacer()
            ProgressView(value: min(max(value, 0), 1)).frame(width: 180)
            Text(value, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(.secondary)
        case .writing(let bytes):
            Text("Saving \(what)…").lineLimit(1)
            Spacer()
            Text(bytes, format: .byteCount(style: .file)).monospacedDigit().foregroundStyle(.secondary)
            ProgressView().controlSize(.small)
        case .ended(let files, let problem):
            if let problem {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text(problem).textSelection(.enabled)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Saved \(files.count > 2 ? "\(files.count.formatted()) files" : files.map(\.lastPathComponent).formatted(.list(type: .and)))")
                    .lineLimit(1)
            }
            Spacer()
            if !files.isEmpty {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files) }
            }
        }
    }
}
