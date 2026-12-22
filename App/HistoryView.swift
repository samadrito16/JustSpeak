import JustSpeakCore
import SwiftUI

struct HistoryView: View {
    @EnvironmentObject var model: AppModel

    private var spokenItems: [(id: String, text: String)] {
        model.history.compactMap { record in
            let text = (record.finalText.isEmpty ? record.rawTranscript : record.finalText)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return (record.id, text)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            if spokenItems.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(spokenItems, id: \.id) { item in
                            Button {
                                TextInserter.copyToClipboard(item.text)
                                model.flashCopied(item.id)
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Text(item.text)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 8)
                                    if model.copiedHistoryID == item.id {
                                        Text("Copied")
                                            .font(.caption)
                                            .foregroundStyle(.green)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.primary.opacity(0.04))
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            model.refreshHistory()
        }
        .alert("Clear all history?", isPresented: $model.showClearHistoryConfirm) {
            Button("Clear Everything", role: .destructive) {
                model.clearHistory()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes every saved transcript and its audio recording. Your word replacements and settings stay.")
        }
    }

    private var topBar: some View {
        HStack {
            Text("History")
                .font(.headline)
            Spacer()
            Button("Clear All", role: .destructive) {
                model.showClearHistoryConfirm = true
            }
            .controlSize(.small)
            .disabled(model.history.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Spacer()
            Text("No dictations yet")
                .font(.headline)
            Text("Hold \(model.settings.dictationHotkey.displayName), speak, and release.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
