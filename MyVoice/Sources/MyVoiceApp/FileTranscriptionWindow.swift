import Cocoa
import SwiftUI
import TinyASRSwift
import UniformTypeIdentifiers
import MyVoiceCore

@MainActor
final class FileTranscriptionViewModel: ObservableObject {
    enum State {
        case idle
        case running(fileName: String, progress: FileTranscription.Progress)
        case finished(url: URL, result: TinyASRFileTranscriber.Result)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var notice: String?

    private let settings: () -> DictationSettings
    private let modelStore: TinyASRModelStore
    private var task: Task<Void, Never>?

    init(modelStore: TinyASRModelStore, settings: @escaping () -> DictationSettings) {
        self.modelStore = modelStore
        self.settings = settings
    }

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Elegir audio o video"
        panel.allowedContentTypes = [.audio, .movie] + ["opus", "ogg", "oga", "webm", "mkv"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        transcribe(url)
    }

    func transcribe(_ url: URL) {
        guard !isRunning else { return }
        notice = nil
        let name = url.lastPathComponent
        state = .running(fileName: name, progress: .preparing)
        let settings = settings(), store = modelStore
        task = Task { [weak self] in
            do {
                let result = try await FileTranscription.transcribe(url, settings: settings, modelStore: store) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.isRunning else { return }
                        self.state = .running(fileName: name, progress: progress)
                    }
                }
                self?.state = .finished(url: url, result: result)
            } catch is CancellationError {
                self?.state = .idle
            } catch {
                self?.state = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    func copy(_ result: TinyASRFileTranscriber.Result) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(result.formatted(as: .plainText), forType: .string)
        notice = "Texto copiado."
    }

    func save(_ result: TinyASRFileTranscriber.Result, from source: URL, as format: TinyASROutputFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "." + format.fileExtension
        panel.directoryURL = source.deletingLastPathComponent()
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(result.formatted(as: format).utf8).write(to: url, options: .atomic)
            notice = "Guardado en «\(url.lastPathComponent)»."
        } catch {
            notice = "No se pudo guardar: \(error.localizedDescription)"
        }
    }
}

struct FileTranscriptionView: View {
    @ObservedObject var vm: FileTranscriptionViewModel
    @State private var isDropTarget = false

    var body: some View {
        Group {
            switch vm.state {
            case .idle:
                prompt(message: "Arrastra aquí un audio o un video")
            case .failed(let message):
                prompt(message: message, isError: true)
            case .running(let fileName, let progress):
                running(fileName: fileName, progress: progress)
            case .finished(let url, let result):
                finished(url: url, result: result)
            }
        }
        .padding(20)
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2).padding(6)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !vm.isRunning, let url = urls.first(where: \.isFileURL) else { return false }
            vm.transcribe(url)
            return true
        } isTargeted: { isDropTarget = $0 && !vm.isRunning }
    }

    private func prompt(message: String, isError: Bool = false) -> some View {
        VStack(spacing: 14) {
            Image(systemName: isError ? "exclamationmark.triangle" : "waveform")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(message).multilineTextAlignment(.center)
            Button("Elegir archivo…") { vm.chooseFile() }
                .keyboardShortcut(.defaultAction)
            Text("El idioma se detecta solo. El archivo no sale de este Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func running(fileName: String, progress: FileTranscription.Progress) -> some View {
        VStack(spacing: 14) {
            Text(fileName).font(.headline).lineLimit(1).truncationMode(.middle)
            switch progress {
            case .preparing:
                ProgressView().progressViewStyle(.linear)
                Text("Preparando el audio…").foregroundStyle(.secondary)
            case .transcribing(let fraction):
                ProgressView(value: min(1, fraction))
                Text("Transcribiendo: \(Int(min(1, fraction) * 100)) %").monospacedDigit().foregroundStyle(.secondary)
            }
            Button("Cancelar", role: .cancel) { vm.cancel() }
                .keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: 360, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
    }

    private func finished(url: URL, result: TinyASRFileTranscriber.Result) -> some View {
        let text = result.formatted(as: .plainText)
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(details(of: result)).font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                Text(text.isEmpty ? "No se encontró voz en este archivo." : text)
                    .foregroundStyle(text.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack {
                Button("Otro archivo…") { vm.chooseFile() }
                Text(vm.notice ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Menu("Guardar") {
                    Button("Texto (.txt)") { vm.save(result, from: url, as: .plainText) }
                    Button("Texto con tiempos (.txt)") { vm.save(result, from: url, as: .timestamps) }
                    Button("Subtítulos (.srt)") { vm.save(result, from: url, as: .srt) }
                }
                .fixedSize()
                .disabled(text.isEmpty)
                Button("Copiar texto") { vm.copy(result) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.isEmpty)
            }
        }
    }

    private func details(of result: TinyASRFileTranscriber.Result) -> String {
        let seconds = Int(result.durationSeconds.rounded())
        let duration = seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
        let language = Locale(identifier: "es").localizedString(forLanguageCode: result.language) ?? result.language
        return "\(duration) · \(language)"
    }
}
