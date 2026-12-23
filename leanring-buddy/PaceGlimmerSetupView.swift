import Combine
import CryptoKit
import SwiftUI

struct PaceGlimmerSetupView: View {
    @ObservedObject private var download = PaceGlimmerDownload.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Muse Glimmer 1.5 on this Mac").font(DS.Typography.sectionTitle)
            Text(
                "Local answers and actions without API fees. The model sleeps after \(PaceGlimmerRuntime.idleMinutes) idle minutes."
            )
            if !FileManager.default.isExecutableFile(atPath: PaceGlimmerRuntime.executable.path) {
                Text("Install the local runtime in Terminal, then reopen these settings.")
                Text("brew install llama.cpp").font(.body.monospaced()).textSelection(.enabled)
            }
            if PaceGlimmerRuntime.installed {
                Label("30B · 4-bit model installed", systemImage: "checkmark.circle")
            } else if download.isRunning {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Downloading and verifying 15.7 GB…")
                    Button("Cancel") { download.cancel() }.pointerCursor()
                }
            } else {
                Button("Download from Meta on Hugging Face · 15.7 GB") { download.start() }
                    .pointerCursor()
                if let error = download.failure { Text(error).foregroundStyle(DS.Colors.warning) }
            }
        }
        .font(DS.Typography.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
private final class PaceGlimmerDownload: ObservableObject {
    static let shared = PaceGlimmerDownload()
    @Published private(set) var isRunning = false
    @Published private(set) var failure: String?
    private var task: Task<Void, Never>?

    func cancel() { task?.cancel() }

    func start() {
        guard !isRunning, !PaceGlimmerRuntime.installed else { return }
        isRunning = true
        failure = nil
        task = Task {
            defer {
                isRunning = false
                task = nil
            }
            do {
                let revision = "916bf4e6737f6e99751310a7d4c569f21da516aa"
                let repository = "https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-GGUF"
                let source = URL(string: "\(repository)/resolve/\(revision)/")!
                    .appending(path: PaceGlimmerRuntime.modelName)
                let (file, response) = try await URLSession.shared.download(from: source)
                guard (response as? HTTPURLResponse)?.statusCode == 200, try await Self.verify(file) else {
                    failure = "Could not verify the download. Please retry."
                    return
                }
                try Task.checkCancellation()
                let destination = PaceGlimmerRuntime.modelURL
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: file, to: destination)
                if PacePlannerTierStore.loadConfiguration().tier == .museGlimmer {
                    PaceGlimmerRuntime.shared.preload()
                }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    @concurrent
    private static func verify(_ file: URL) async throws -> Bool {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
            == "ded20b3bb3e98b9872a53e6e4c59b4b2e4c77d793c9559ac5c534d415addeb91"
    }
}
