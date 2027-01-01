import AppKit
import PhotosLibraryKit
import SwiftUI

/// Saves the finished edited file of one item, exactly as Photos has it. Downloads it first if needed.
@MainActor @Observable
final class EditedFileSave: Identifiable {
    enum State {
        case starting
        case downloading(Double)
        case writing(Int64)
        case finished([URL])
        case failed(String)
    }

    let asset: Asset
    private(set) var state = State.starting
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        switch state {
        case .starting, .downloading, .writing: true
        case .finished, .failed: false
        }
    }

    init(asset: Asset) { self.asset = asset }

    /// `onEnd` gets whether it was cancelled.
    func start(from library: PhotosLibrary, to folder: URL, onEnd: @escaping (Bool) -> Void) {
        task = Task {
            // A large file can take hours, so the Mac shouldn't go to sleep meanwhile.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Saving an edited file")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                let files = try await SystemPhotos.saveEditedFiles(of: asset, in: library, to: folder) { progress in
                    self.update(progress)
                }
                state = .finished(files)
                onEnd(false)
            } catch {
                if !Task.isCancelled { state = .failed(error.localizedDescription) }
                onEnd(Task.isCancelled)
            }
        }
    }

    /// Returns once what was written so far is gone.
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

/// Shows the edited files being saved, below whatever else the window shows.
struct EditedFileSaves: View {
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

    @ViewBuilder private func row(_ save: EditedFileSave) -> some View {
        let name = save.asset.filename
        switch save.state {
        case .starting:
            Text("Preparing the edited version of \(name)…").lineLimit(1)
            Spacer()
            ProgressView().controlSize(.small)
        case .downloading(let value):
            Text("Downloading the edited version of \(name)…").lineLimit(1)
            Spacer()
            ProgressView(value: min(max(value, 0), 1)).frame(width: 180)
            Text(value, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(.secondary)
        case .writing(let bytes):
            Text("Saving the edited version of \(name)…").lineLimit(1)
            Spacer()
            Text(bytes, format: .byteCount(style: .file)).monospacedDigit().foregroundStyle(.secondary)
            ProgressView().controlSize(.small)
        case .finished(let files):
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text("Saved \(files.map(\.lastPathComponent).formatted(.list(type: .and)))").lineLimit(1)
            Spacer()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files) }
        case .failed(let problem):
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text("Couldn’t save the edited version of \(name). \(problem)").textSelection(.enabled)
            Spacer()
        }
    }
}
