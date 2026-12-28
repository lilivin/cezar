import SwiftUI
import WidgetKit

/// The complication: how many tasks wait on you (spec 2026-12-25-phone-reply-from-notification § 1b). The
/// watch app writes the count after each inbox it reads and reloads this timeline.
struct WaitingEntry: TimelineEntry {
    let date: Date
    let count: Int
}

struct WaitingProvider: TimelineProvider {
    func placeholder(in context: Context) -> WaitingEntry { WaitingEntry(date: Date(), count: 0) }

    func getSnapshot(in context: Context, completion: @escaping (WaitingEntry) -> Void) { completion(entry()) }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WaitingEntry>) -> Void) {
        completion(Timeline(entries: [entry()], policy: .after(Date(timeIntervalSinceNow: 30 * 60))))
    }

    private func entry() -> WaitingEntry { WaitingEntry(date: Date(), count: WatchCountStore().read() ?? 0) }
}

struct WaitingView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WaitingEntry

    var body: some View {
        switch family {
        case .accessoryCorner:
            Text("\(entry.count)")
                .widgetLabel("waiting")
        case .accessoryInline:
            Text("Cezar: \(entry.count) waiting")
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Text("Cezar").font(.headline)
                Text("\(entry.count) waiting on you")
            }
        default:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: "tray.full")
                    Text("\(entry.count)").font(.headline)
                }
            }
        }
    }
}

@main
struct WaitingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "cezar.waiting", provider: WaitingProvider()) { entry in
            WaitingView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Waiting")
        .description("Tasks waiting on you")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}
