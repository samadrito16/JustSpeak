import AppKit
import JustSpeakCore
import SwiftUI

@MainActor
final class IndicatorModel: ObservableObject {
    @Published var state: CoordinatorState = .idle
    @Published var engine: String?
    @Published var dictationHotkeyName: String = HotkeyTrigger.rightOption.displayName
    @Published var commandHotkeyName: String = HotkeyTrigger.rightCommand.displayName
    @Published var usesAICleanup: Bool = false
    @Published var partialTranscript: String = ""
}

/// The floating, click-through indicator shown near the bottom of the screen while listening or processing.
@MainActor
final class IndicatorPanelController {
    private let model = IndicatorModel()
    private var panel: NSPanel?

    func update(state: CoordinatorState, engine: String?, usesAICleanup: Bool = false) {
        model.state = state
        model.usesAICleanup = usesAICleanup
        if let engine { model.engine = engine }
        if state.showsIndicator {
            show()
        } else {
            hide()
        }
    }

    func updateEngine(_ engine: String?) {
        model.engine = engine
    }

    func updatePartial(_ text: String) {
        model.partialTranscript = text
    }

    func updateHotkeys(dictation: String, command: String) {
        model.dictationHotkeyName = dictation
        model.commandHotkeyName = command
    }

    func show() {
        guard let panel = self.panel ?? makePanel() else { return }
        let size = panel.frame.size
        position(panel, size: size)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func close() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    private func makePanel() -> NSPanel? {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 112),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.animationBehavior = .utilityWindow

        let view = IndicatorView(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        let hosting = NSHostingView(rootView: view)
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    private func position(_ panel: NSPanel, size: NSSize) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 110)
        panel.setFrameOrigin(origin)
    }
}

struct IndicatorView: View {
    @ObservedObject var model: IndicatorModel

    private var accent: Color {
        switch model.state {
        case .listening(let mode): return mode == .dictation ? .blue : .purple
        case .processing(let mode): return mode == .dictation ? .blue : .purple
        case .success: return .green
        case .fallback: return .orange
        case .noSpeech: return .secondary
        case .error: return .red
        case .starting, .idle: return .secondary
        }
    }

    private var title: String {
        switch model.state {
        case .idle: return "JustSpeak"
        case .starting: return "Starting…"
        case .listening(let mode): return mode == .dictation ? "Listening" : "Listening for a command"
        case .processing(let mode): return mode == .dictation ? "Finishing…" : "Running command…"
        case .success: return "Done"
        case .fallback: return "Ready to copy"
        case .noSpeech: return "No speech detected"
        case .error: return "Couldn't do that"
        }
    }

    private var subtitle: String? {
        switch model.state {
        case .idle, .success:
            return nil
        case .starting(let mode):
            return mode == .dictation ? "Opening the microphone" : "Opening the microphone for a command"
        case .listening(let mode):
            return mode == .dictation ? "Release \(model.dictationHotkeyName) · double-tap for hands-free · Esc cancels" : "Release \(model.commandHotkeyName) · Esc cancels"
        case .processing(let mode):
            if mode == .dictation {
                return model.usesAICleanup
                    ? "Cleaning up and inserting your text"
                    : "Transcribing and inserting your text"
            }
            return "Working on your command"
        case .fallback(let message):
            return message
        case .noSpeech:
            return "Nothing was inserted"
        case .error(let message):
            return message
        }
    }

    private var isListening: Bool {
        if case .listening = model.state { return true }
        return false
    }

    private var isProcessing: Bool {
        if case .processing = model.state { return true }
        return false
    }

    private var symbol: String {
        switch model.state {
        case .idle, .starting: return "waveform"
        case .listening: return "waveform"
        case .processing: return "waveform"
        case .success: return "checkmark.circle.fill"
        case .fallback: return "doc.on.doc.fill"
        case .noSpeech: return "questionmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 11) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.18))
                    .frame(width: 24, height: 24)
                if isProcessing {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                } else {
                    Circle()
                        .fill(accent)
                        .frame(width: 9, height: 9)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isListening && !model.partialTranscript.isEmpty {
                    Text(model.partialTranscript)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.82))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 6)

            if let engine = model.engine, isListening || isProcessing {
                Text(engine)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minWidth: 200, maxWidth: 330, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
        )
        .shadow(color: .black.opacity(0.28), radius: 9, x: 0, y: 4)
        .padding(10)
        .fixedSize(horizontal: false, vertical: true)
    }
}
