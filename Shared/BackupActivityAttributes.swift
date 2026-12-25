import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// 备份上传灵动岛 / 锁屏实时活动的数据契约（主 App 与 FotosWidget 共享）。
struct BackupActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable {
            case scanning
            case uploading
            case done
            case failed
        }

        var phase: Phase
        var finished: Int
        var total: Int
        var uploaded: Int
        var duplicates: Int
        var failed: Int
        var currentFile: String
        var message: String

        var progress: Double {
            guard total > 0 else { return phase == .done ? 1 : 0 }
            return min(1, max(0, Double(finished) / Double(total)))
        }
    }

    var startedAt: Date
}
#endif
