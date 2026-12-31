import Cocoa
import SwiftUI
import MyVoiceCore

/// Brand tokens shared across the My-Voice HUD and Preferences UI.
enum MyVoicePalette {
    /// Signal Vermilion — signature industrial hardware accent (#E84A27).
    static let vermilion = Color(red: 0.910, green: 0.290, blue: 0.153)
    static let vermilionBright = Color(red: 0.985, green: 0.435, blue: 0.290)
    static let vermilionDeep = Color(red: 0.780, green: 0.215, blue: 0.100)
    static let warmPorcelain = Color(red: 0.957, green: 0.949, blue: 0.929)
    static let brushedSand = Color(red: 0.784, green: 0.722, blue: 0.616)
    static let titaniumInk = Color(red: 0.078, green: 0.082, blue: 0.094)

    static let vermilionNS = NSColor(srgbRed: 0.910, green: 0.290, blue: 0.153, alpha: 1.0)
}

@MainActor
final class DictationHUDViewModel: ObservableObject {
    @Published var snapshot = DictationSnapshot()
    @Published var statusBanner: String?
    @Published var trigger: DictationTrigger = .bothCommands
    @Published var appearance: DictationAppearance = .glass
    @Published var isPresented: Bool = false
    /// Fast-attack / silky-release envelope smoothed for organic 60 fps bar surge.
    @Published var smoothedLevel: Double = 0
    @Published var isDemoMode: Bool = false

    func ingestLevel(_ raw: Float) {
        let target = Double(min(1.0, max(0.0, raw)))
        // Fast attack (0.68) so voice surges punch immediately; gentle release (0.28) so bars glide smoothly.
        let alpha = target > smoothedLevel ? 0.68 : 0.28
        smoothedLevel = smoothedLevel + (target - smoothedLevel) * alpha
    }
}

/// Non-activating floating capsule HUD displaying the 6-bar dual-tone waveform,
/// live streaming transcript, and tactile vermilion send button without ever stealing focus.
@MainActor
final class DictationHUDPanel {
    private static let panelWidth: CGFloat = 564
    private static let panelHeight: CGFloat = 128

    private let panel: NSPanel
    let viewModel = DictationHUDViewModel()
    private var dismissTimer: Timer?
    private var demoTimer: Timer?
    private var orderOutWorkItem: DispatchWorkItem?
    private var isPanelVisible = false
    private var visibilityGeneration: UInt64 = 0

    var onStopTapped: (() -> Void)?
    var onCancelTapped: (() -> Void)?

    init() {
        let initialRect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.panelHeight)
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
        p.hasShadow = false // SwiftUI renders a crisp capsule-shaped shadow inside the padded canvas.
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = false
        p.isMovableByWindowBackground = true
        p.becomesKeyOnlyIfNeeded = true

        self.panel = p

        let rootView = DictationHUDContainerView(
            model: viewModel,
            onStop: { [weak self] in self?.onStopTapped?() },
            onCancel: { [weak self] in self?.onCancelTapped?() }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = initialRect
        p.contentView = hosting
    }

    func update(snapshot: DictationSnapshot) {
        stopDemoTimer()
        viewModel.isDemoMode = false
        dismissTimer?.invalidate()
        dismissTimer = nil
        viewModel.statusBanner = nil
        viewModel.snapshot = snapshot
        viewModel.ingestLevel(snapshot.audioLevel)

        switch snapshot.phase {
        case .idle:
            animateOut()
        case .loadingModel, .listening, .finalizing, .error:
            presentIfNeeded()
        }
    }

    func showTransientBanner(_ message: String, duration: TimeInterval = 2.2) {
        stopDemoTimer()
        viewModel.isDemoMode = false
        dismissTimer?.invalidate()
        viewModel.statusBanner = message
        presentIfNeeded()

        dismissTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.viewModel.snapshot.phase == .idle {
                    self.animateOut(clearBannerOnComplete: true)
                }
            }
        }
    }

    /// Shows an interactive 3.4-second animated preview on desktop so the user can test
    /// entry/exit springs, voice-reactive waveform motion, and Glass/Dark/Light themes live.
    func showThemePreview() {
        guard viewModel.snapshot.phase == .idle else { return }
        stopDemoTimer()
        dismissTimer?.invalidate()
        dismissTimer = nil

        viewModel.isDemoMode = true
        viewModel.statusBanner = nil
        viewModel.snapshot = DictationSnapshot(
            phase: .listening,
            liveText: "Dictado local en tiempo real, sin nube.",
            audioLevel: 0.35,
            language: viewModel.snapshot.language,
            elapsedSeconds: 3
        )
        presentIfNeeded()

        let start = Date()
        demoTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.viewModel.isDemoMode else {
                    self?.stopDemoTimer()
                    return
                }
                let t = Date().timeIntervalSince(start)
                if t >= 3.4 {
                    self.stopDemoTimer()
                    self.viewModel.isDemoMode = false
                    self.viewModel.snapshot = DictationSnapshot(phase: .idle, language: self.viewModel.snapshot.language)
                    self.animateOut()
                    return
                }
                // Simulate natural speech cadence with voice swells and short pauses.
                let wave = max(0.08, 0.45 + 0.38 * sin(t * 5.2) * cos(t * 2.1) + 0.14 * sin(t * 11.3))
                self.viewModel.ingestLevel(Float(wave))
                self.viewModel.snapshot.elapsedSeconds = t
            }
        }
    }

    func hide() {
        stopDemoTimer()
        viewModel.isDemoMode = false
        dismissTimer?.invalidate()
        dismissTimer = nil
        animateOut(clearBannerOnComplete: true)
    }

    // MARK: - Smooth Non-Stuttering Show / Hide

    private func presentIfNeeded() {
        orderOutWorkItem?.cancel()
        orderOutWorkItem = nil
        visibilityGeneration &+= 1

        if !isPanelVisible {
            positionNearBottomCenter()
            panel.orderFrontRegardless()
            isPanelVisible = true
            viewModel.isPresented = false
            // Trigger spring on the next run-loop tick so SwiftUI animates from initial off-scale state.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isPanelVisible else { return }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.78, blendDuration: 0.08)) {
                    self.viewModel.isPresented = true
                }
            }
        } else if !viewModel.isPresented {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
                viewModel.isPresented = true
            }
        }
    }

    private func animateOut(clearBannerOnComplete: Bool = false) {
        guard isPanelVisible else {
            if clearBannerOnComplete { viewModel.statusBanner = nil }
            return
        }
        orderOutWorkItem?.cancel()
        visibilityGeneration &+= 1
        let expectedGen = visibilityGeneration

        withAnimation(.easeIn(duration: 0.17)) {
            viewModel.isPresented = false
        }

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.visibilityGeneration == expectedGen else { return }
                self.panel.orderOut(nil)
                self.isPanelVisible = false
                self.viewModel.smoothedLevel = 0
                if clearBannerOnComplete {
                    self.viewModel.statusBanner = nil
                }
            }
        }
        orderOutWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.19, execute: work)
    }

    private func stopDemoTimer() {
        demoTimer?.invalidate()
        demoTimer = nil
    }

    private func positionNearBottomCenter() {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let x = visible.midX - Self.panelWidth / 2
        let y = visible.minY + 22
        panel.setFrame(NSRect(x: x, y: y, width: Self.panelWidth, height: Self.panelHeight), display: true)
    }
}

// MARK: - Native Frosted Glass Backing

private struct CapsuleGlassBacking: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.layer?.cornerRadius = cornerRadius
    }
}

// MARK: - Floating Container with Entry/Exit Spring

private struct DictationHUDContainerView: View {
    @ObservedObject var model: DictationHUDViewModel
    let onStop: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            DictationCapsuleView(
                appearance: model.appearance,
                phase: model.snapshot.phase,
                statusBanner: model.statusBanner,
                headerTitle: headerTitle,
                displayText: displayText,
                language: model.snapshot.language,
                elapsedSeconds: model.snapshot.elapsedSeconds,
                audioLevel: model.smoothedLevel,
                stopHint: model.trigger.stopHint,
                isAnimating: model.isPresented,
                useRealBehindWindowGlass: true,
                onStop: onStop,
                onCancel: onCancel
            )
            .scaleEffect(model.isPresented ? 1.0 : 0.90)
            .offset(y: model.isPresented ? 0 : 16)
            .opacity(model.isPresented ? 1.0 : 0.0)
        }
        .frame(width: 564, height: 128)
    }

    private var headerTitle: String {
        switch model.snapshot.phase {
        case .loadingModel: return "Cargando modelo local…"
        case .listening: return "Escuchando · \(model.trigger.shortLabel)"
        case .finalizing: return "Insertando texto…"
        case .error: return "Aviso"
        case .idle: return ""
        }
    }

    private var displayText: String {
        switch model.snapshot.phase {
        case .error(let msg): return msg
        case .loadingModel: return "Preparando TinyASR 100% offline"
        case .listening, .finalizing:
            return model.snapshot.liveText.isEmpty
                ? "Dictado local en tiempo real, sin nube."
                : model.snapshot.liveText
        case .idle: return ""
        }
    }
}

// MARK: - Reusable Capsule Pill (Used by both Live HUD and Preferences Live Preview)

struct DictationCapsuleView: View {
    let appearance: DictationAppearance
    let phase: DictationSnapshot.Phase
    let statusBanner: String?
    let headerTitle: String
    let displayText: String
    let language: String
    let elapsedSeconds: Double
    let audioLevel: Double
    let stopHint: String
    let isAnimating: Bool
    let useRealBehindWindowGlass: Bool
    let onStop: (() -> Void)?
    let onCancel: (() -> Void)?

    @State private var isStopHovered = false
    @State private var isCancelHovered = false

    private let pillHeight: CGFloat = 78

    var body: some View {
        ZStack {
            capsuleBackground

            if let banner = statusBanner, phase == .idle {
                bannerContent(banner)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                activeContent
            }
        }
        .frame(width: 512, height: pillHeight)
        .clipShape(Capsule(style: .continuous))
        .overlay(capsuleBorder)
        .shadow(color: shadowColor, radius: 18, x: 0, y: 9)
        .shadow(color: Color.black.opacity(appearance == .light ? 0.08 : 0.28), radius: 4, x: 0, y: 2)
    }

    @ViewBuilder
    private var capsuleBackground: some View {
        switch appearance {
        case .glass:
            ZStack {
                if useRealBehindWindowGlass {
                    CapsuleGlassBacking(cornerRadius: pillHeight / 2)
                } else {
                    LinearGradient(
                        colors: [
                            Color(red: 0.20, green: 0.21, blue: 0.23).opacity(0.76),
                            Color(red: 0.12, green: 0.13, blue: 0.15).opacity(0.84)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
                // Subtle translucent smoke layer preserves glass depth and high text contrast on any wallpaper.
                LinearGradient(
                    colors: [
                        Color(red: 0.16, green: 0.165, blue: 0.18).opacity(0.32),
                        Color(red: 0.08, green: 0.085, blue: 0.10).opacity(0.46)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }

        case .dark:
            LinearGradient(
                colors: [
                    Color(red: 0.125, green: 0.130, blue: 0.145),
                    Color(red: 0.075, green: 0.078, blue: 0.088)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

        case .light:
            LinearGradient(
                colors: [
                    Color(red: 0.992, green: 0.988, blue: 0.980),
                    Color(red: 0.945, green: 0.935, blue: 0.916)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    @ViewBuilder
    private var capsuleBorder: some View {
        switch appearance {
        case .glass:
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.48),
                            Color.white.opacity(0.14),
                            Color.white.opacity(0.28)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.2
                )

        case .dark:
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.24),
                            Color.white.opacity(0.06),
                            Color.white.opacity(0.14)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.15
                )

        case .light:
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.95),
                            Color.black.opacity(0.12)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.1
                )
        }
    }

    private func bannerContent(_ message: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(MyVoicePalette.vermilion.opacity(0.18))
                    .frame(width: 30, height: 30)
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(MyVoicePalette.vermilion)
            }
            Text(message)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(primaryTextColor)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
    }

    private var activeContent: some View {
        HStack(spacing: 15) {
            // Left: Signature 6-bar dual-tone waveform (3 Vermilion + 3 Brushed Silver/Graphite)
            leftIndicator
                .frame(width: 46, height: 40)

            // Center: Crisp typography + compact telemetry
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(headerTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(secondaryHeaderColor)
                        .lineLimit(1)

                    Text(language.uppercased())
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(badgeTextColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badgeFillColor)
                        .clipShape(Capsule())

                    if phase == .listening {
                        Text(formatTime(elapsedSeconds))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(mutedMetaColor)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)
                }

                Text(displayText)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(primaryTextColor)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(.easeOut(duration: 0.12), value: displayText)
            }

            // Right: Tactile Cancel + Iconic Signal Vermilion ↑ Action Button
            if phase == .listening {
                HStack(spacing: 8) {
                    if let onCancel {
                        Button(action: onCancel) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(cancelIconColor)
                                .frame(width: 26, height: 26)
                                .background(cancelBgColor.opacity(isCancelHovered ? 1.0 : 0.72))
                                .clipShape(Circle())
                                .scaleEffect(isCancelHovered ? 1.06 : 1.0)
                                .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isCancelHovered)
                        }
                        .buttonStyle(.plain)
                        .onHover { isCancelHovered = $0 }
                        .help("Cancelar (Esc)")
                    }

                    Button(action: { onStop?() }) {
                        ZStack {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [MyVoicePalette.vermilionBright, MyVoicePalette.vermilion],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(width: 38, height: 38)
                                .shadow(
                                    color: MyVoicePalette.vermilion.opacity(isStopHovered ? 0.55 : 0.34),
                                    radius: isStopHovered ? 10 : 6,
                                    x: 0,
                                    y: 2
                                )

                            Image(systemName: "arrow.up")
                                .font(.system(size: 15.5, weight: .bold))
                                .foregroundStyle(Color.white)
                        }
                        .scaleEffect(isStopHovered ? 1.07 : 1.0)
                        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isStopHovered)
                    }
                    .buttonStyle(.plain)
                    .onHover { isStopHovered = $0 }
                    .help(stopHint)
                }
            }
        }
        .padding(.leading, 22)
        .padding(.trailing, 18)
    }

    @ViewBuilder
    private var leftIndicator: some View {
        switch phase {
        case .listening:
            DualToneWaveformView(
                level: audioLevel,
                mode: .listening,
                appearance: appearance,
                isActive: isAnimating
            )
        case .loadingModel, .finalizing:
            DualToneWaveformView(
                level: 0.35,
                mode: .processing,
                appearance: appearance,
                isActive: isAnimating
            )
        case .error:
            ZStack {
                Circle()
                    .fill(MyVoicePalette.vermilion.opacity(0.18))
                    .frame(width: 36, height: 36)
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(MyVoicePalette.vermilion)
            }
        case .idle:
            EmptyView()
        }
    }

    // MARK: - Theme-Aware Colors

    private var primaryTextColor: Color {
        switch appearance {
        case .glass, .dark: return MyVoicePalette.warmPorcelain
        case .light: return MyVoicePalette.titaniumInk
        }
    }

    private var secondaryHeaderColor: Color {
        switch appearance {
        case .glass: return Color.white.opacity(0.76)
        case .dark: return Color(red: 0.72, green: 0.73, blue: 0.76)
        case .light: return Color(red: 0.35, green: 0.37, blue: 0.41)
        }
    }

    private var mutedMetaColor: Color {
        switch appearance {
        case .glass: return Color.white.opacity(0.55)
        case .dark: return Color(red: 0.56, green: 0.57, blue: 0.61)
        case .light: return Color(red: 0.46, green: 0.48, blue: 0.52)
        }
    }

    private var badgeFillColor: Color {
        switch appearance {
        case .glass: return Color.white.opacity(0.13)
        case .dark: return Color.white.opacity(0.09)
        case .light: return Color.black.opacity(0.07)
        }
    }

    private var badgeTextColor: Color {
        switch appearance {
        case .glass, .dark: return MyVoicePalette.brushedSand
        case .light: return MyVoicePalette.titaniumInk.opacity(0.80)
        }
    }

    private var cancelBgColor: Color {
        switch appearance {
        case .glass: return Color.white.opacity(0.14)
        case .dark: return Color.white.opacity(0.10)
        case .light: return Color.black.opacity(0.08)
        }
    }

    private var cancelIconColor: Color {
        switch appearance {
        case .glass, .dark: return Color.white.opacity(0.82)
        case .light: return MyVoicePalette.titaniumInk.opacity(0.70)
        }
    }

    private var shadowColor: Color {
        switch appearance {
        case .glass: return Color.black.opacity(0.36)
        case .dark: return Color.black.opacity(0.48)
        case .light: return Color.black.opacity(0.16)
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Iconic 6-Bar Dual-Tone Acoustic Waveform (3 Vermilion + 3 Silver/Titanium)

private struct DualToneWaveformView: View {
    enum Mode {
        case listening
        case processing
    }

    let level: Double
    let mode: Mode
    let appearance: DictationAppearance
    let isActive: Bool

    // Exact silhouette ratios matching the My-Voice Hero Banner:
    // Left 3 (Vermilion): short, medium, tallest | Right 3 (Silver/Charcoal): medium, tall, short
    private static let baseWeights: [Double] = [0.30, 0.62, 1.00, 0.56, 0.80, 0.34]
    private static let harmonicSpeeds: [Double] = [4.6, 6.1, 5.3, 6.7, 5.0, 4.3]
    private static let phaseOffsets: [Double] = [0.0, 0.95, 1.90, 2.85, 3.80, 4.75]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isActive)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                // Soft voice-reactive vermilion micro-glow behind the left 3 acoustic bars.
                if mode == .listening {
                    Circle()
                        .fill(MyVoicePalette.vermilion.opacity(0.10 + level * 0.28))
                        .frame(width: 28 + level * 14, height: 28 + level * 14)
                        .blur(radius: 10)
                        .offset(x: -8)
                }

                HStack(spacing: 3.4) {
                    ForEach(0..<6, id: \.self) { i in
                        let height = barHeight(index: i, time: t)
                        Capsule(style: .continuous)
                            .fill(barGradient(index: i))
                            .frame(width: 4.2, height: height)
                    }
                }
            }
        }
    }

    private func barHeight(index i: Int, time t: TimeInterval) -> CGFloat {
        let minH: Double = 7.0
        let maxH: Double = 36.0
        let weight = Self.baseWeights[i]

        switch mode {
        case .listening:
            let wave = 0.5 + 0.5 * sin(t * Self.harmonicSpeeds[i] + Self.phaseOffsets[i])
            let secondary = 0.5 + 0.5 * cos(t * (Self.harmonicSpeeds[i] * 0.58) - Double(i) * 0.7)
            let organic = wave * 0.72 + secondary * 0.28

            // Gentle living idle breathing (22%–36%) + dramatic expressive voice surge up to 100%.
            let idleFraction = weight * (0.28 + 0.14 * organic)
            let voiceBoost = level * (0.58 + 0.42 * organic) * (0.65 + 0.35 * weight)
            let combined = min(1.0, max(0.16, idleFraction + voiceBoost))
            return CGFloat(minH + combined * (maxH - minH))

        case .processing:
            // Smooth left-to-right scanning pulse across the 6 bars while loading or finalizing.
            let scan = 0.5 + 0.5 * sin(t * 6.5 - Double(i) * 0.65)
            let combined = 0.22 + scan * 0.56 * (0.55 + 0.45 * weight)
            return CGFloat(minH + combined * (maxH - minH))
        }
    }

    private func barGradient(index i: Int) -> LinearGradient {
        if i < 3 {
            // Left 3 bars: Signal Vermilion
            return LinearGradient(
                colors: [MyVoicePalette.vermilionBright, MyVoicePalette.vermilion, MyVoicePalette.vermilionDeep],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            // Right 3 bars: Brushed Warm Silver (Glass / Dark) or Anodized Graphite (Light)
            switch appearance {
            case .glass, .dark:
                return LinearGradient(
                    colors: [Color.white, Color(red: 0.87, green: 0.85, blue: 0.82), Color(red: 0.72, green: 0.70, blue: 0.66)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            case .light:
                return LinearGradient(
                    colors: [Color(red: 0.30, green: 0.32, blue: 0.36), Color(red: 0.14, green: 0.15, blue: 0.18)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }
}
