import ActivityKit
import SwiftUI
import WidgetKit

/// 备份上传实时活动（锁屏卡片 + 灵动岛紧凑/极简/展开三态）。
struct BackupLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BackupActivityAttributes.self) { context in
            BackupLockScreenView(state: context.state)
                .activityBackgroundTint(Color(.secondarySystemBackground).opacity(0.92))
                .activitySystemActionForegroundColor(.blue)
                .widgetURL(URL(string: "homeroll://backup"))
        } dynamicIsland: { context in
            let s = context.state
            let accent = Self.accent(for: s)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ZStack {
                        Circle()
                            .fill(accent.opacity(0.18))
                            .frame(width: 38, height: 38)
                        Image(systemName: Self.icon(for: s))
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                    .padding(.leading, 4)
                    .padding(.top, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 1) {
                        if s.total > 0 {
                            Text("\(s.finished)/\(s.total)")
                                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                            Text("\(Int((s.progress * 100).rounded()))%")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(accent)
                        } else {
                            Text(Self.shortStatus(for: s))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(accent)
                        }
                    }
                    .padding(.trailing, 4)
                    .padding(.top, 2)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.title(for: s))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(Self.subtitle(for: s))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 7) {
                        if s.phase == .scanning && s.total == 0 {
                            ProgressView()
                                .progressViewStyle(.linear)
                                .tint(accent)
                        } else {
                            ProgressView(value: s.progress)
                                .tint(accent)
                        }
                        HStack(spacing: 10) {
                            statPill(label: String(localized: "上传"), value: s.uploaded, color: .white.opacity(0.85))
                            statPill(label: String(localized: "跳过"), value: s.duplicates, color: .white.opacity(0.6))
                            if s.failed > 0 {
                                statPill(label: String(localized: "失败"), value: s.failed, color: .orange)
                            }
                            Spacer()
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: Self.icon(for: s))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.leading, 2)
                    .accessibilityLabel(Self.title(for: s))
            } compactTrailing: {
                if s.phase == .done && s.failed == 0 {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.green)
                        .padding(.trailing, 2)
                        .accessibilityLabel(String(localized: "备份已完成"))
                } else if s.total > 0 {
                    Text("\(s.finished)/\(s.total)")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .padding(.trailing, 2)
                } else {
                    Text(Self.shortStatus(for: s))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.trailing, 2)
                }
            } minimal: {
                if s.phase == .uploading && s.total > 0 {
                    Gauge(value: s.progress) {
                        Image(systemName: "arrow.up")
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(accent)
                    .accessibilityLabel(Self.title(for: s))
                    .accessibilityValue("\(Int((s.progress * 100).rounded()))%")
                } else {
                    Image(systemName: Self.icon(for: s))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                        .accessibilityLabel(Self.title(for: s))
                }
            }
            .widgetURL(URL(string: "homeroll://backup"))
            .keylineTint(accent)
        }
    }

    private func statPill(label: String, value: Int, color: Color) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.white.opacity(0.55))
            Text("\(value)").fontWeight(.semibold).monospacedDigit().foregroundStyle(color)
        }
        .font(.system(size: 10.5))
    }

    static func accent(for s: BackupActivityAttributes.ContentState) -> Color {
        if s.phase == .failed || (s.phase == .done && s.failed > 0) { return .orange }
        if s.phase == .done { return .green }
        return .blue
    }

    static func icon(for s: BackupActivityAttributes.ContentState) -> String {
        switch s.phase {
        case .scanning: "sparkle.magnifyingglass"
        case .uploading: "icloud.and.arrow.up.fill"
        case .done: s.failed > 0 ? "exclamationmark.icloud.fill" : "checkmark.icloud.fill"
        case .failed: "exclamationmark.icloud.fill"
        }
    }

    static func title(for s: BackupActivityAttributes.ContentState) -> String {
        switch s.phase {
        case .scanning: String(localized: "正在检查新照片…")
        case .uploading: String(localized: "正在备份照片")
        case .done: s.failed > 0 ? String(localized: "备份完成（部分失败）") : String(localized: "备份已完成")
        case .failed: String(localized: "备份失败")
        }
    }

    static func shortStatus(for s: BackupActivityAttributes.ContentState) -> String {
        switch s.phase {
        case .scanning: String(localized: "扫描")
        case .uploading: String(localized: "备份")
        case .done: String(localized: "完成")
        case .failed: String(localized: "失败")
        }
    }

    static func subtitle(for s: BackupActivityAttributes.ContentState) -> String {
        if !s.message.isEmpty { return s.message }
        if !s.currentFile.isEmpty { return s.currentFile }
        if s.phase == .done {
            return String(localized: "已上传 \(s.uploaded) · 跳过 \(s.duplicates)")
        }
        return "HomeRoll"
    }
}

private struct BackupLockScreenView: View {
    let state: BackupActivityAttributes.ContentState

    private var accent: Color { BackupLiveActivity.accent(for: state) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(accent.opacity(0.16))
                        .frame(width: 34, height: 34)
                    Image(systemName: BackupLiveActivity.icon(for: state))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(accent)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(BackupLiveActivity.title(for: state))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(BackupLiveActivity.subtitle(for: state))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if state.total > 0 {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("\(state.finished)/\(state.total)")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                        Text("\(Int((state.progress * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(accent)
                    }
                }
            }

            if state.phase == .scanning && state.total == 0 {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(accent)
            } else {
                ProgressView(value: state.progress)
                    .tint(accent)
            }

            HStack(spacing: 12) {
                Text(String(localized: "已上传 \(state.uploaded)"))
                    .foregroundStyle(.secondary)
                if state.duplicates > 0 {
                    Text(String(localized: "跳过 \(state.duplicates)"))
                        .foregroundStyle(.secondary)
                }
                if state.failed > 0 {
                    Text(String(localized: "失败 \(state.failed)"))
                        .foregroundStyle(.orange)
                }
                Spacer()
                Text("HomeRoll")
                    .foregroundStyle(.secondary)
            }
            .font(.caption2.monospacedDigit())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }
}
