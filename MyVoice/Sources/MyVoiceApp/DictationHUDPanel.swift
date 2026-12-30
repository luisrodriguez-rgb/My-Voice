import Cocoa
import SwiftUI
import MyVoiceCore

@MainActor
final class DictationHUDViewModel: ObservableObject {
    @Published var snapshot = DictationSnapshot()
    @Published var statusBanner: String?
    @Published var trigger: DictationTrigger = .bothCommands
}

/// Non-activating floating HUD panel displaying live waveform bars and streaming transcript
/// without ever stealing keyboard focus from the user's target application.
@MainActor
final class DictationHUDPanel {
    private let panel: NSPanel
    let viewModel = DictationHUDViewModel()
    private var dismissTimer: Timer?

    var onStopTapped: (() -> Void)?
    var onCancelTapped: (() -> Void)?

    init() {
        let initialRect = NSRect(x: 0, y: 0, width: 460, height: 84)
        let p = NSPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = false
        p.isMovableByWindowBackground = true

        self.panel = p

        let rootView = DictationHUDContentView(
            model: viewModel,
            onStop: { [weak self] in self?.onStopTapped?() },
            onCancel: { [weak self] in self?.onCancelTapped?() }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = initialRect
        p.contentView = hosting
    }

    func update(snapshot: DictationSnapshot) {
        dismissTimer?.invalidate()
        dismissTimer = nil
        viewModel.statusBanner = nil
        viewModel.snapshot = snapshot

        switch snapshot.phase {
        case .idle:
            panel.orderOut(nil)
        case .loadingModel, .listening, .finalizing, .error:
            positionNearBottomCenter()
            panel.orderFrontRegardless()
        }
    }

    func showTransientBanner(_ message: String, duration: TimeInterval = 2.2) {
        dismissTimer?.invalidate()
        viewModel.statusBanner = message
        positionNearBottomCenter()
        panel.orderFrontRegardless()
        dismissTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.viewModel.snapshot.phase == .idle {
                    self.viewModel.statusBanner = nil
                    self.panel.orderOut(nil)
                }
            }
        }
    }

    func hide() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        viewModel.statusBanner = nil
        panel.orderOut(nil)
    }

    private func positionNearBottomCenter() {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let width: CGFloat = 480
        let height: CGFloat = 86
        let x = visible.midX - width / 2
        let y = visible.minY + 34
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }
}

private struct VisualEffectBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = 18
        v.layer?.masksToBounds = true
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct DictationHUDContentView: View {
    @ObservedObject var model: DictationHUDViewModel
    let onStop: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            VisualEffectBlur()
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                )

            if let banner = model.statusBanner, model.snapshot.phase == .idle {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(banner)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 18)
            } else {
                HStack(spacing: 14) {
                    statusIndicator

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(headerTitle)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(model.snapshot.language.uppercased())
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.2))
                                .clipShape(Capsule())
                            if model.snapshot.phase == .listening {
                                Text(formatTime(model.snapshot.elapsedSeconds))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }

                        Text(displayText)
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .truncationMode(.head)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if model.snapshot.phase == .listening {
                        HStack(spacing: 6) {
                            Button(action: onCancel) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .frame(width: 26, height: 26)
                                    .background(Color.white.opacity(0.1))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("Cancelar (Esc)")

                            Button(action: onStop) {
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.system(size: 24))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .help(model.trigger.stopHint)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .frame(width: 480, height: 86)
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch model.snapshot.phase {
        case .listening:
            WaveformBars(level: model.snapshot.audioLevel)
                .frame(width: 34, height: 28)
        case .loadingModel, .finalizing:
            ProgressView()
                .controlSize(.small)
                .frame(width: 34, height: 28)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 20))
                .foregroundStyle(.orange)
                .frame(width: 34, height: 28)
        case .idle:
            EmptyView()
        }
    }

    private var headerTitle: String {
        switch model.snapshot.phase {
        case .loadingModel: return "Cargando modelo TinyASR..."
        case .listening: return "Escuchando · \(model.trigger.stopHint)"
        case .finalizing: return "Insertando..."
        case .error: return "Error"
        case .idle: return ""
        }
    }

    private var displayText: String {
        switch model.snapshot.phase {
        case .error(let msg): return msg
        case .loadingModel: return "Preparando reconocimiento 100% local"
        case .listening, .finalizing:
            return model.snapshot.liveText.isEmpty ? "Empieza a hablar..." : model.snapshot.liveText
        case .idle: return ""
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct WaveformBars: View {
    let level: Float
    private let weights: [CGFloat] = [0.45, 0.85, 1.0, 0.75, 0.4]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<weights.count, id: \.self) { i in
                let amp = max(0.16, CGFloat(level) * weights[i])
                Capsule()
                    .fill(Color.red.opacity(0.9))
                    .frame(width: 4, height: 6 + amp * 20)
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
    }
}
