#if !DOUCUN_COMPAT
import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct DownloadActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var stage: String
        var item: String
        var speed: String
        var fraction: Double?
    }
}
#endif
