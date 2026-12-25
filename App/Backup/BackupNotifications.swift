import Foundation
import UIKit
import UserNotifications

/// 备份完成 / 失败本地通知（仅在有实际上传或失败时发送，避免静默空跑打扰用户）。
@MainActor
enum BackupNotifications {
    private static let key = "backup.notify"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: key) }

    static func set(_ on: Bool) async -> Bool {
        if on {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            UserDefaults.standard.set(granted, forKey: key)
            return granted
        }
        UserDefaults.standard.set(false, forKey: key)
        return false
    }

    static func notifyFinished(uploaded: Int, duplicates: Int, failed: Int) {
        guard enabled, UIApplication.shared.applicationState != .active, (uploaded > 0 || failed > 0) else { return }
        let content = UNMutableNotificationContent()
        if failed > 0 && uploaded == 0 {
            content.title = String(localized: "备份未全部完成")
            content.body = String(localized: "\(failed) 个项目上传失败，点击查看详情。")
        } else if failed > 0 {
            content.title = String(localized: "备份完成（部分失败）")
            content.body = String(localized: "已上传 \(uploaded) 个，失败 \(failed) 个。")
        } else {
            content.title = String(localized: "备份已完成")
            if duplicates > 0 {
                content.body = String(localized: "已上传 \(uploaded) 个新项目，跳过 \(duplicates) 个已存在。")
            } else {
                content.body = String(localized: "已上传 \(uploaded) 个新项目到服务器。")
            }
        }
        content.sound = .default
        content.userInfo = ["url": "homeroll://backup"]
        let req = UNNotificationRequest(
            identifier: "backup-finished-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        Task { try? await UNUserNotificationCenter.current().add(req) }
    }

    static func notifyFailed(_ message: String) {
        guard enabled, UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "备份失败")
        content.body = message
        content.sound = .default
        content.userInfo = ["url": "homeroll://backup"]
        let req = UNNotificationRequest(
            identifier: "backup-failed-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        Task { try? await UNUserNotificationCenter.current().add(req) }
    }
}
