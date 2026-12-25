import Foundation
import ActivityKit

/// 管理备份上传期间的灵动岛 / 锁屏实时活动生命周期（带节流，避免频繁刷新被系统丢弃）。
@MainActor
enum BackupActivityController {
    private static let key = "backup.liveActivity"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            if !newValue { endImmediately() }
        }
    }

    private static var activityID: String?
    private static var lastUpdate: Date = .distantPast
    private static var lastPhase: BackupActivityAttributes.ContentState.Phase?
    private static var requestFailedForRun = false

    static func start(phase: BackupActivityAttributes.ContentState.Phase, total: Int) {
        guard enabled, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        requestFailedForRun = false
        let state = BackupActivityAttributes.ContentState(
            phase: phase, finished: 0, total: total,
            uploaded: 0, duplicates: 0, failed: 0,
            currentFile: "", message: ""
        )
        lastUpdate = Date()
        lastPhase = phase
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(120))

        if let id = activityID {
            Task { await Self.performUpdate(id, content: content) }
            return
        }
        let attrs = BackupActivityAttributes(startedAt: Date())
        if let created = try? Activity.request(attributes: attrs, content: content, pushType: nil) {
            activityID = created.id
            let keepID = created.id
            Task { await Self.endAll(except: keepID) }
        } else {
            requestFailedForRun = true
            Task { await Self.endAll(except: nil) }
        }
    }

    static func update(
        phase: BackupActivityAttributes.ContentState.Phase,
        finished: Int,
        total: Int,
        uploaded: Int,
        duplicates: Int,
        failed: Int,
        currentFile: String,
        message: String = "",
        force: Bool = false
    ) {
        guard enabled else { return }
        guard let id = activityID else {
            if !requestFailedForRun && phase == .uploading && total > 0 {
                start(phase: phase, total: total)
            }
            return
        }
        let now = Date()
        // 节流：相同阶段最多每 0.4s 刷新一次，阶段切换或强制更新立即推送
        if !force && phase == lastPhase && now.timeIntervalSince(lastUpdate) < 0.4 {
            return
        }
        lastUpdate = now
        lastPhase = phase
        let state = BackupActivityAttributes.ContentState(
            phase: phase, finished: finished, total: total,
            uploaded: uploaded, duplicates: duplicates, failed: failed,
            currentFile: currentFile, message: message
        )
        let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(120))
        Task { await Self.performUpdate(id, content: content) }
    }

    static func finish(
        phase: BackupActivityAttributes.ContentState.Phase,
        finished: Int,
        total: Int,
        uploaded: Int,
        duplicates: Int,
        failed: Int,
        message: String = ""
    ) {
        requestFailedForRun = false
        guard let id = activityID else { return }
        activityID = nil
        lastPhase = nil
        // 没有实际上传也没有失败（如 0 个待传）时直接立即收起
        if phase == .done && uploaded == 0 && failed == 0 {
            Task { await Self.performEnd(id, content: nil, policy: .immediate) }
            return
        }
        let state = BackupActivityAttributes.ContentState(
            phase: phase, finished: finished, total: total,
            uploaded: uploaded, duplicates: duplicates, failed: failed,
            currentFile: "", message: message
        )
        let content = ActivityContent(state: state, staleDate: nil)
        let dismissAfter: TimeInterval = (phase == .failed || failed > 0) ? 30 : 8
        let policy = ActivityUIDismissalPolicy.after(Date().addingTimeInterval(dismissAfter))
        Task { await Self.performEnd(id, content: content, policy: policy) }
    }

    static func endImmediately() {
        requestFailedForRun = false
        activityID = nil
        lastPhase = nil
        Task { await Self.endAll(except: nil) }
    }

    nonisolated private static func performUpdate(
        _ id: String,
        content: ActivityContent<BackupActivityAttributes.ContentState>
    ) async {
        guard let act = Activity<BackupActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await act.update(content)
    }

    nonisolated private static func performEnd(
        _ id: String,
        content: ActivityContent<BackupActivityAttributes.ContentState>?,
        policy: ActivityUIDismissalPolicy
    ) async {
        guard let act = Activity<BackupActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await act.end(content, dismissalPolicy: policy)
    }

    nonisolated private static func endAll(except keepID: String?) async {
        for act in Activity<BackupActivityAttributes>.activities where act.id != keepID {
            await act.end(nil, dismissalPolicy: .immediate)
        }
    }
}
