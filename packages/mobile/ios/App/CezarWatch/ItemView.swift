import SwiftUI

/// One waiting task: its summary, Read aloud, and Reply (spec 2026-12-25-phone-reply-from-notification § 1b).
struct ItemView: View {
    let item: WatchMessage.Item
    let startWithReply: Bool

    @StateObject private var speaker = Speaker()
    @State private var replying = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(item.computer) · \(item.workspace)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(item.title)
                    .font(.headline)
                Text(item.summary.isEmpty ? WatchText.kindWords(item.kind) : item.summary)
                    .font(.body)
                Button {
                    if speaker.speaking { speaker.stop() } else { speaker.speak(WatchText.spoken(item)) }
                } label: {
                    Label(speaker.speaking ? "Stop" : "Read", systemImage: speaker.speaking ? "stop.fill" : "speaker.wave.2.fill")
                }
                NavigationLink {
                    ReplyView(item: item)
                } label: {
                    Label("Reply", systemImage: "mic.fill")
                }
            }
        }
        .navigationTitle(item.workspace)
        .navigationDestination(isPresented: $replying) { ReplyView(item: item) }
        .onAppear { if startWithReply { replying = true } }
        .onDisappear { speaker.stop() }
    }
}
