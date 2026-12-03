import SwiftUI
import WidgetKit

@main
struct SwiftPiliWidgetsBundle: WidgetBundle {
    var body: some Widget {
        DownloadLiveActivityWidget()
        BangumiScheduleWidget()
        PopularFeedWidget()
        QuickActionsWidget()
        ClipboardLinkControlWidget()
        SearchControlWidget()
        DownloadsControlWidget()
    }
}
