import AppKit
import JustSpeakCore
import SwiftUI

@MainActor
final class FallbackModel: ObservableObject {
    @Published var title: String = "Text ready to copy"
    @Published var text: String = ""
    @Published var copied: Bool = false
}

struct FallbackPanelView: View {
    @ObservedObject var model: FallbackModel
    var onCopy: () -> Void
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(model.title)
                    .font(.headline)
                Spacer()
                if model.copied {
                    Text("Copied")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .transition(.opacity)
                }
            }

            Text("JustSpeak didn't paste automatically, so your text is ready here. It is already on the clipboard with a transient marker so clipboard managers skip it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                Text(model.text)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )

            HStack {
                Button("Copy Again") {
                    onCopy()
                }
                Spacer()
                Button("Done") {
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(minWidth: 440, minHeight: 260)
    }
}

/// A floating panel shown when text could not be pasted (for example the user switched apps while
/// JustSpeak was processing). The text is selectable, and one click copies it again.
@MainActor
final class FallbackPanelController {
    private let model = FallbackModel()
    private var panel: NSPanel?

    func show(title: String, text: String) {
        model.title = title
        model.text = text
        model.copied = false

        let panel = self.panel ?? makePanel()
        panel.title = title
        self.panel = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 340),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "JustSpeak — Text ready to copy"
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .moveToActiveSpace]
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: 420, height: 260)

        let view = FallbackPanelView(
            model: model,
            onCopy: { [weak self] in
                guard let self else { return }
                TextInserter.copyToClipboard(self.model.text)
                self.model.copied = true
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    self?.model.copied = false
                }
            },
            onClose: { [weak self] in
                self?.closePanelAndReturnFocus()
            }
        )
        panel.contentView = NSHostingView(rootView: view)
        panel.center()
        return panel
    }

    /// Closing the panel returns focus to whatever app the user was using.
    private func closePanelAndReturnFocus() {
        panel?.orderOut(nil)
        NSApp.hide(nil)
    }
}
