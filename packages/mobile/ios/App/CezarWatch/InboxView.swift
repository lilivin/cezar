import SwiftUI

/// What waits on you: workspace, title and age, newest first (spec 2026-12-25-phone-reply-from-notification § 1b).
struct InboxView: View {
    @EnvironmentObject private var store: WatchStore
    @State private var path: [WatchStore.Opened] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let notice = notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if store.items.isEmpty && store.phone == .reachable {
                    Text("Nothing waits on you")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.items, id: \.id) { item in
                    NavigationLink(value: WatchStore.Opened(itemId: item.id, reply: false)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.workspace)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text(item.title)
                                .font(.headline)
                                .lineLimit(2)
                            Text(WatchText.age(item.at, now: Date()))
                                .font(.footnote)
                                .foregroundStyle(item.kind == "failed" ? .red : .secondary)
                        }
                    }
                }
                Button {
                    store.refresh(notify: false)
                } label: {
                    Label(store.refreshing ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(store.refreshing)
            }
            .navigationTitle("Cezar")
            .navigationDestination(for: WatchStore.Opened.self) { opened in
                if let item = store.items.first(where: { $0.id == opened.itemId }) {
                    ItemView(item: item, startWithReply: opened.reply, startReading: opened.read)
                } else {
                    Text("This task no longer waits on you")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: store.opened) { _, opened in
            guard let opened else { return }
            path = [opened]
            store.opened = nil
        }
    }

    private var notice: String? {
        switch store.phone {
        case .unreachable: return "iPhone not reachable" + (store.pendingDrafts > 0 ? " · \(store.pendingDrafts) reply waiting to send" : "")
        case .refused(let reason): return "Update CezarBot on your iPhone (\(reason))"
        case .unknown, .reachable: return store.pendingDrafts > 0 ? "\(store.pendingDrafts) reply waiting to send" : nil
        }
    }
}
