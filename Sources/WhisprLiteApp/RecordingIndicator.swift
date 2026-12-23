import AppKit
import SwiftUI
import WhisprLiteCore

/// One nonactivating panel. Its only timer exists while visible and recording.
@MainActor final class RecordingIndicator {
    private static let meterInterval = 0.1
    private static let fade = 0.14
    private var panel: IndicatorPanel?
    private var host: NSHostingView<RecordingPill>?
    private var presentation: IndicatorPresentation?
    private let activity = AudioActivityDisplay()
    private var meterTimer: Timer?
    var activitySource: (() -> Float)?
    var onCancel: (() -> Void)?
    var onCopy: (() -> Void)?
    private lazy var cancelAction: () -> Void = { [weak self] in self?.onCancel?() }
    private lazy var copyAction: () -> Void = { [weak self] in self?.onCopy?() }

    func update(state: DictationState, message: String, demo: Bool, canCopy: Bool,
                isCancelling: Bool, showActivity: Bool = true,
                notice: String? = nil, rawTranscription: Bool = false) {
        guard state != .idle || notice != nil else { hide(); return }
        let next = IndicatorPresentation(state: state, message: message, demo: demo,
            canCopy: canCopy, isCancelling: isCancelling, showActivity: showActivity,
            notice: notice, rawTranscription: rawTranscription)
        guard next != presentation else { return }
        // A pill still fading out counts as hidden: it moves to the pointer's screen again.
        let wasShown = presentation != nil
        presentation = next
        if state == .recording && showActivity {
            if meterTimer == nil {
                let timer = Timer(timeInterval: Self.meterInterval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sampleActivity() }
                }
                timer.tolerance = 0.025
                RunLoop.main.add(timer, forMode: .common); meterTimer = timer
            }
        } else { stopMeter() }
        let size = next.size
        if panel == nil {
            let window = IndicatorPanel(contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false
            window.level = .floating; window.hidesOnDeactivate = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.isReleasedWhenClosed = false; window.sharingType = .none
            window.setAccessibilityLabel("Whispr Lite dictation status")
            panel = window
        }
        guard let panel else { return }
        let center = panel.frame.midX, bottom = panel.frame.minY
        let view = RecordingPill(presentation: next, activity: activity,
            cancel: cancelAction, copy: copyAction)
        if let host { host.rootView = view }
        else {
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []; host.frame = NSRect(origin: .zero, size: size)
            panel.contentView = host; self.host = host
        }
        panel.setContentSize(size)
        host?.frame = NSRect(origin: .zero, size: size)
        if wasShown { panel.setFrameOrigin(NSPoint(x: center - size.width / 2, y: bottom)) }
        else {
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 20))
            }
            if !panel.isVisible { panel.alphaValue = 0 }
            panel.ignoresMouseEvents = false
            panel.orderFrontRegardless()
            fade(panel, to: 1)
        }
    }
    private func sampleActivity() { activity.update(activitySource?() ?? 0) }
    private func stopMeter() { meterTimer?.invalidate(); meterTimer = nil; activity.reset() }
    func hide() {
        stopMeter()
        guard presentation != nil, let panel else { return }
        presentation = nil
        panel.ignoresMouseEvents = true
        fade(panel, to: 0) { [weak self] in
            // The next press can arrive during the fade; leave its pill up.
            if self?.presentation == nil { self?.panel?.orderOut(nil) }
        }
    }
    private func fade(_ panel: NSPanel, to alpha: CGFloat, completion: @escaping @MainActor () -> Void = {}) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fade
            panel.animator().alphaValue = alpha
        }, completionHandler: { MainActor.assumeIsolated(completion) })
    }
}

@MainActor private final class IndicatorPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
struct IndicatorPresentation: Equatable {
    let state: DictationState
    let message: String
    let demo: Bool
    let canCopy: Bool
    var isCancelling = false
    var showActivity = true
    var notice: String? = nil
    var rawTranscription = false
    var needsAttention: Bool { state == .error || (state == .idle && notice != nil) }
    var size: NSSize { needsAttention ? NSSize(width: 372, height: 94) : NSSize(width: demo ? 296 : 268, height: 64) }
}
extension DictationState {
    var symbolName: String {
        switch self {
        case .recording: "mic.fill"
        case .processing, .inserting: "ellipsis"
        case .error: "exclamationmark.circle.fill"
        case .idle: "mic"
        }
    }
}
/// The last second or so of microphone levels, newest first.
@MainActor final class AudioActivityDisplay: ObservableObject {
    static let barCount = 13
    private static let silence = [CGFloat](repeating: 0, count: barCount)
    @Published private(set) var levels = silence
    func update(_ value: Float) {
        let level = CGFloat(min(1, max(0, value.isFinite ? value : 0)))
        let next = [level] + levels.dropLast()
        // Silence publishes nothing once the last sound has left the wave.
        if next != levels { levels = next }
    }
    func reset() { if levels != Self.silence { levels = Self.silence } }
}
/// The icon's waveform: rounded bars, resting as dots.
private struct ActivityBars: Shape {
    static let barWidth: CGFloat = 2.5
    let levels: [CGFloat]
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let step = (rect.width - Self.barWidth) / CGFloat(max(1, levels.count - 1))
        for (index, level) in levels.enumerated() {
            let height = max(Self.barWidth, level * rect.height)
            path.addRoundedRect(in: CGRect(x: rect.minX + CGFloat(index) * step, y: rect.midY - height / 2,
                                           width: Self.barWidth, height: height),
                                cornerSize: CGSize(width: Self.barWidth / 2, height: Self.barWidth / 2))
        }
        return path
    }
}
/// The icon's text caret, where the speech ends up.
private struct Caret: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let corner = CGSize(width: 1, height: 1)
        path.addRoundedRect(in: CGRect(x: rect.midX - 1, y: rect.minY, width: 2, height: rect.height), cornerSize: corner)
        for y in [rect.minY, rect.maxY - 2] {
            path.addRoundedRect(in: CGRect(x: rect.minX, y: y, width: rect.width, height: 2), cornerSize: corner)
        }
        return path
    }
}
struct RecordingPill: View {
    let presentation: IndicatorPresentation
    let activity: AudioActivityDisplay
    let cancel: () -> Void
    let copy: () -> Void
    @State private var hoveringClose = false
    private var title: String {
        switch presentation.state {
        case .recording: "Listening"
        case .processing: presentation.isCancelling ? "Cancelling" : "Processing"
        case .inserting: "Inserting"
        case .error: "Needs attention"
        case .idle: presentation.notice == nil ? "Ready" : "Check dictation"
        }
    }
    private var badgeColor: Color {
        presentation.needsAttention ? .orange : presentation.state == .recording ? .red : Brand.violet
    }
    private var pillShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: presentation.needsAttention ? 20 : 24, style: .continuous)
    }
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: presentation.needsAttention ? "exclamationmark" : presentation.state.symbolName)
                .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                .frame(width: 26, height: 26).background(badgeColor.gradient, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(presentation.demo ? DemoLabel.tagged(title) : title).font(.system(size: 13, weight: .semibold))
                if presentation.needsAttention {
                    Text(presentation.state == .error
                         ? [presentation.message, presentation.notice].compactMap { $0 }.joined(separator: " ")
                         : presentation.message)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(presentation.notice == nil ? 2 : 3)
                } else if presentation.rawTranscription {
                    Text("Raw transcription").font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if presentation.state == .recording && presentation.showActivity {
                AudioActivityWave(activity: activity).frame(width: 62, height: 20).accessibilityHidden(true)
            }
            if presentation.needsAttention && presentation.canCopy {
                Button("Copy", action: copy).buttonStyle(.bordered).controlSize(.small)
            }
            Button(action: cancel) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(hoveringClose ? 0.18 : 0.08), in: Circle())
                    .contentShape(Circle())
            }
                .buttonStyle(.plain).onHover { hoveringClose = $0 }
                .accessibilityLabel(presentation.needsAttention ? "Dismiss dictation status" : "Cancel dictation")
        }.padding(.leading, 11).padding(.trailing, 12).padding(.vertical, 10)
            .modifier(PillSurface(shape: pillShape))
            .padding(8)
            .help(presentation.state == .recording ? "Release to finish · Escape to cancel" : title)
            .accessibilityHint(presentation.state == .recording ? "Release your shortcut to finish. Press Escape to cancel." : "")
    }
}

/// Liquid Glass where macOS has it, otherwise the material it replaced.
private struct PillSurface: ViewModifier {
    let shape: RoundedRectangle
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
        }
    }
}

/// Observe only this decoration; the surface, labels and controls stay static.
private struct AudioActivityWave: View {
    @ObservedObject var activity: AudioActivityDisplay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    /// With Reduce Motion the bars keep their places and only follow the current level.
    private var levels: [CGFloat] {
        guard reduceMotion, let current = activity.levels.first else { return activity.levels }
        return activity.levels.indices.map { current * sin((CGFloat($0) + 0.5) / CGFloat(activity.levels.count) * .pi) }
    }
    var body: some View {
        HStack(spacing: 5) {
            ActivityBars(levels: levels).fill(Brand.speech(colorScheme))
            Caret().fill(Brand.caret(colorScheme)).frame(width: 7)
        }
    }
}
