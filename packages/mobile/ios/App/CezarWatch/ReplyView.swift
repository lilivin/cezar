import SwiftUI

/// Dictate (or scribble, or type) a reply, see the transcript, then Send (spec
/// 2026-12-25-phone-reply-from-notification § 1b). The field opens the system text input, dictation first.
struct ReplyView: View {
    let item: WatchMessage.Item

    @EnvironmentObject private var store: WatchStore
    @State private var text = ""
    @State private var sending = false
    @State private var outcome: WatchMessage.Outcome?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Dictate a reply", text: $text)
                if !text.isEmpty {
                    Text(text)
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                Button {
                    sending = true
                    store.send(item, text: text) { result in
                        sending = false
                        outcome = result
                        if result == .sent { text = "" }
                    }
                } label: {
                    Label(sending ? "Sending…" : "Send", systemImage: "paperplane.fill")
                }
                .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let outcome {
                    Text(WatchText.outcomeWords(outcome))
                        .font(.footnote)
                        .foregroundStyle(outcome == .sent ? .green : .orange)
                }
            }
        }
        .navigationTitle("Reply")
        .onAppear { if text.isEmpty, let draft = store.draft(for: item) { text = draft } }
    }
}
