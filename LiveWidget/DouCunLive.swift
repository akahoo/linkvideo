import ActivityKit
import SwiftUI
import WidgetKit

@main
struct DouCunLive: Widget {
    private let mint = Color(red: 0.28, green: 0.89, blue: 0.77)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivity.self) { context in
            VStack(spacing: 12) {
                HStack {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(mint).font(.title2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("DouCun").font(.headline)
                        Text(context.state.item).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(context.state.stage).font(.subheadline.bold())
                        rate(context).font(.caption)
                    }
                }
                progress(context)
            }.foregroundStyle(.white).padding(16)
                .activityBackgroundTint(Color(red: 0.07, green: 0.11, blue: 0.13))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("DouCun", systemImage: "arrow.down.circle").foregroundStyle(mint)
                }
                DynamicIslandExpandedRegion(.trailing) { rate(context).font(.headline) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 9) {
                        HStack {
                            Text(context.state.stage)
                            Spacer()
                            Text(context.state.item).foregroundStyle(.secondary)
                        }.font(.subheadline)
                        progress(context)
                    }.padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(mint)
            } compactTrailing: {
                rate(context).font(.caption2.bold()).frame(maxWidth: 76)
            } minimal: {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(mint)
            }.keylineTint(mint)
        }
    }

    private func rate(_ context: ActivityViewContext<DownloadActivity>) -> some View {
        let state = context.state
        let stale: Bool
        if #available(iOSApplicationExtension 16.2, *) { stale = context.isStale } else { stale = false }
        return Text(stale ? "待更新" : (state.speed.isEmpty ? state.stage : state.speed))
            .foregroundStyle(mint).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
    }

    @ViewBuilder private func progress(_ context: ActivityViewContext<DownloadActivity>) -> some View {
        if let value = context.state.fraction {
            HStack {
                ProgressView(value: value).tint(mint)
                Text(value.formatted(.percent.precision(.fractionLength(0)))).font(.caption.monospacedDigit())
            }
        }
    }
}
