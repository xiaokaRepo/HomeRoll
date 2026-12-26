import SwiftUI
import UIKit

/// 个人中心 / 统一设置中心（iOS 27 Liquid Glass 分组设置风格）。
/// 可作为底部「我的」Tab 内嵌展示，也可作为 Sheet 弹出。
struct SettingsView: View {
    var embedded: Bool = false
    @Environment(AppModel.self) private var app
    @Environment(TimelineStore.self) private var timeline
    @Environment(\.dismiss) private var dismiss
    @State private var checkUpdates = UpdateCheck.enabled
    @State private var perfLogEnabled = PerfLog.enabled
    @State private var sync = OfflineSync.shared
    @State private var showShared = false
    @State private var showDuplicates = false
    @State private var showLargeVideos = false
    @State private var showLocked = false
    @State private var refreshing = false
    @State private var confirmSignOut = false
    @State private var confirmClearCache = false
    @State private var confirmClearSearch = false
    @State private var cacheBytes: Int64 = 0
    @State private var stats = ProfileStatsModel()
    @State private var lastHeatmapVersion = -1

    private var serverHostText: String {
        guard let url = ImmichClient.shared.baseURL else { return String(localized: "Nicht angemeldet") }
        if let host = url.host {
            if let port = url.port { return "\(host):\(port)" }
            return host
        }
        return url.absoluteString
    }

    private var statusColor: Color {
        guard ImmichClient.shared.baseURL != nil else { return .secondary }
        return Connectivity.shared.serverOffline ? .orange : .green
    }

    private var backupSummary: String {
        let b = BackupEngine.shared
        if b.paused { return String(localized: "Backup pausiert") }
        if !b.enabled { return String(localized: "Backup ist aus") }
        if b.phase == .uploading, b.total > 0 {
            return String(localized: "\(max(0, b.total - b.finished)) Objekte werden gesichert …")
        }
        if let p = b.pending, p > 0 {
            return String(localized: "\(p) 张待同步")
        }
        return String(localized: "Backup ist aktiv")
    }

    var body: some View {
        @Bindable var app = app
        @Bindable var sync = sync
        NavigationStack {
            List {
                // 1. 账户名片（含照片/视频/缓存核心指标）
                Section {
                    accountHeroCard
                        .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16))
                }

                // 1.5 拍摄日期热力图 & 服务器资源/任务状态
                if !stats.heatmap.days.isEmpty {
                    Section {
                        CaptureHeatmapCard(data: stats.heatmap)
                            .listRowInsets(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
                    }
                }

                if stats.storage != nil || !stats.workers.isEmpty {
                    Section {
                        ServerStatusCard(
                            storage: stats.storage,
                            serverStats: stats.serverStats,
                            workers: stats.workers
                        )
                        .listRowInsets(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
                    }
                }

                // 2. 存储与离线
                Section("存储与离线") {
                    SettingsNavRow(
                        icon: "icloud.and.arrow.up",
                        title: String(localized: "Backup & Offline"),
                        value: backupSummary
                    ) {
                        if !embedded { dismiss() }
                        app.showBackup = true
                    }

                    SettingsNavRow(
                        icon: "person.2",
                        title: String(localized: "Geteilte Mediathek")
                    ) { showShared = true }

                    HStack(spacing: 12) {
                        SettingsRowLabel(
                            icon: "internaldrive",
                            title: String(localized: "Große Vorschauen höchstens")
                        )
                        Spacer(minLength: 8)
                        Picker(selection: $sync.previewLimitGB) {
                            Text(String(localized: "Keine")).tag(-1)
                            Text("2 GB").tag(2)
                            Text("10 GB").tag(10)
                            Text("30 GB").tag(30)
                            Text(String(localized: "Alle")).tag(0)
                        } label: {
                            EmptyView()
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .tint(.secondary)
                    }

                    Button {
                        confirmClearCache = true
                    } label: {
                        HStack(spacing: 12) {
                            SettingsRowLabel(
                                icon: "trash",
                                title: String(localized: "Offline-Speicher leeren"),
                                tint: .red,
                                titleColor: .red
                            )
                            Spacer(minLength: 8)
                            if cacheBytes > 0 {
                                Text(Self.formatBytes(cacheBytes))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                }

                // 3. 图库管理
                Section("图库管理") {
                    SettingsNavRow(
                        icon: "square.on.square",
                        title: String(localized: "Duplikate")
                    ) { showDuplicates = true }

                    SettingsNavRow(
                        icon: "film",
                        title: String(localized: "Große Videos")
                    ) { showLargeVideos = true }

                    SettingsNavRow(
                        icon: "lock",
                        title: String(localized: "Gesperrter Ordner")
                    ) { showLocked = true }
                }

                // 4. 显示与浏览
                Section("显示与浏览") {
                    HStack(spacing: 12) {
                        SettingsRowLabel(
                            icon: "circle.lefthalf.filled",
                            title: String(localized: "Erscheinungsbild", table: "Theme")
                        )
                        Spacer(minLength: 8)
                        Picker(selection: $app.theme) {
                            ForEach(AppTheme.allCases) { t in
                                Text(t.title).tag(t)
                            }
                        } label: {
                            EmptyView()
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .tint(.secondary)
                    }

                    Toggle(isOn: $app.sortByAdded) {
                        SettingsRowLabel(
                            icon: "arrow.up.arrow.down",
                            title: String(localized: "Nach zuletzt hinzugefügten Inhalten sortieren")
                        )
                    }
                    Toggle(isOn: $app.aspectGrid) {
                        SettingsRowLabel(
                            icon: "aspectratio",
                            title: String(localized: "Seitenverhältnisraster")
                        )
                    }
                    Toggle(isOn: $app.autoplay) {
                        SettingsRowLabel(
                            icon: "play.square",
                            title: String(localized: "Videos & Live Photos automatisch abspielen")
                        )
                    }
                    Toggle(isOn: $app.alwaysOriginal) {
                        SettingsRowLabel(
                            icon: "sun.max",
                            title: String(localized: "Original immer anzeigen (HDR)")
                        )
                    }
                    Toggle(isOn: $app.showScreenshots) {
                        SettingsRowLabel(
                            icon: "camera.viewfinder",
                            title: String(localized: "Bildschirmfotos")
                        )
                    }
                    Toggle(isOn: $app.showShared) {
                        SettingsRowLabel(
                            icon: "person.2.crop.square.stack",
                            title: String(localized: "Mit dir geteilt")
                        )
                    }
                }

                // 5. 搜索
                Section {
                    HStack(spacing: 12) {
                        SettingsRowLabel(
                            icon: "magnifyingglass",
                            title: String(localized: "默认搜索模式")
                        )
                        Spacer(minLength: 8)
                        Picker(selection: $app.searchMode) {
                            ForEach(SearchMode.allCases) { m in
                                Text(m.title).tag(m)
                            }
                        } label: {
                            EmptyView()
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .tint(.secondary)
                    }

                    Button {
                        confirmClearSearch = true
                    } label: {
                        SettingsRowLabel(
                            icon: "clock.arrow.circlepath",
                            title: String(localized: "清空搜索历史")
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                } header: {
                    Text(String(localized: "Suchen"))
                }

                // 6. 诊断与更新
                Section("诊断与更新") {
                    Toggle(isOn: $perfLogEnabled) {
                        SettingsRowLabel(
                            icon: "gauge.with.dots.needle.33percent",
                            title: String(localized: "Leistungsprotokoll")
                        )
                    }
                    .onChange(of: perfLogEnabled) { _, on in
                        PerfLog.enabled = on
                        if on { PerfLog.start() }
                    }

                    if FileManager.default.fileExists(atPath: PerfLog.url.path) {
                        ShareLink(item: PerfLog.url) {
                            SettingsRowLabel(
                                icon: "square.and.arrow.up",
                                title: String(localized: "Leistungsprotokoll teilen")
                            )
                        }
                        Button {
                            PerfLog.clear()
                        } label: {
                            SettingsRowLabel(
                                icon: "xmark.circle",
                                title: String(localized: "Protokoll leeren"),
                                tint: .red,
                                titleColor: .red
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                    }

                    Toggle(isOn: $checkUpdates) {
                        SettingsRowLabel(
                            icon: "arrow.down.circle",
                            title: String(localized: "Auf neue Versionen hinweisen")
                        )
                    }
                    .onChange(of: checkUpdates) { _, on in
                        UpdateCheck.enabled = on
                        if on { Task { await UpdateCheck.shared.run(force: true) } }
                    }
                }

                // 7. 关于
                Section("关于") {
                    HStack(spacing: 12) {
                        SettingsRowLabel(icon: "info.circle", title: String(localized: "版本"))
                        Spacer(minLength: 8)
                        Text(verbatim: "HomeRoll \(AppInfo.version)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 12) {
                        SettingsRowLabel(icon: "server.rack", title: String(localized: "服务器"))
                        Spacer(minLength: 8)
                        Text(verbatim: ImmichClient.shared.baseURL?.scheme?.uppercased() ?? "-")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.appFill2))
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(16)
            .contentMargins(.top, 4, for: .scrollContent)
            .contentMargins(.bottom, embedded ? 96 : 16, for: .scrollContent)
            .collapseTabsOnScroll(active: embedded)
            .refreshable {
                await refreshAll(showToast: false)
            }
            .navigationTitle(embedded ? String(localized: "我的") : String(localized: "Einstellungen", table: "Theme"))
            .navigationBarTitleDisplayMode(embedded ? .large : .inline)
            .toolbar {
                ToolbarItemGroup(placement: embedded ? .topBarTrailing : .topBarLeading) {
                    refreshToolbarButton
                    signOutToolbarButton
                }
                if !embedded {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Fertig", table: "Theme")) { dismiss() }.bold()
                    }
                }
            }
            .sheet(isPresented: $showShared) { SharedLibraryView() }
            .sheet(isPresented: $showDuplicates) { NavigationStack { DuplicatesScreen() } }
            .sheet(isPresented: $showLargeVideos) { NavigationStack { LargeVideosScreen() } }
            .sheet(isPresented: $showLocked) {
                NavigationStack { LockGate(title: Category.lockedFolder.title) { LockedFolderScreen() } }
            }
            .task {
                stats.rebuildHeatmap(from: timeline.allLoaded)
                lastHeatmapVersion = timeline.version
                async let loadStats: Void = stats.load()
                async let loadCache: Int64 = Task.detached {
                    Int64(OfflineStore.shared.bytes(.thumbnail) + OfflineStore.shared.bytes(.preview))
                }.value
                cacheBytes = await loadCache
                await loadStats
                stats.rebuildHeatmap(from: timeline.allLoaded)
                lastHeatmapVersion = timeline.version
            }
            .onChange(of: timeline.version) { _, v in
                // 仅在「我的」可见时重算热力图，避免隐藏状态下切换 Tab 或后台加载抢主线程
                guard !embedded || app.tab == .profile else { return }
                stats.rebuildHeatmap(from: timeline.allLoaded)
                lastHeatmapVersion = v
            }
            .onChange(of: app.tab) { _, tab in
                guard embedded, tab == .profile, timeline.version != lastHeatmapVersion else { return }
                stats.rebuildHeatmap(from: timeline.allLoaded)
                lastHeatmapVersion = timeline.version
            }
            .confirmationDialog(String(localized: "Abmelden"), isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button(String(localized: "Abmelden"), role: .destructive) {
                    app.signOut(timeline)
                    if !embedded { dismiss() }
                }
                Button(String(localized: "Abbrechen"), role: .cancel) {}
            }
            .confirmationDialog(String(localized: "Gespeicherte Vorschauen löschen?"), isPresented: $confirmClearCache, titleVisibility: .visible) {
                Button(String(localized: "Löschen"), role: .destructive) {
                    OfflineStore.shared.clear()
                    ImageCache.shared.purge()
                    cacheBytes = 0
                }
                Button(String(localized: "Abbrechen"), role: .cancel) {}
            } message: {
                Text(String(localized: "Auf dem Server bleibt alles. Die Vorschauen werden danach im WLAN neu geladen."))
            }
            .confirmationDialog(String(localized: "清空搜索历史"), isPresented: $confirmClearSearch, titleVisibility: .visible) {
                Button(String(localized: "Löschen"), role: .destructive) {
                    UserDefaults.standard.removeObject(forKey: "recentQueries")
                    SearchResultCache.shared.clear()
                    app.toast(String(localized: "已清空搜索历史"))
                }
                Button(String(localized: "Abbrechen"), role: .cancel) {}
            }
        }
        .presentationDetents(embedded ? [] : [.large])
    }

    private var accountHeroCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                UserAvatar(id: app.userID, name: app.userName, size: 58)
                    .overlay(Circle().stroke(Color.primary.opacity(0.08), lineWidth: 1))
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.userName.isEmpty ? "HomeRoll" : app.userName)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)
                        Text(serverHostText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let v = stats.serverVersion, !v.isEmpty {
                            Text(verbatim: v)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            Divider().opacity(0.6)

            HStack(spacing: 0) {
                heroMetric(
                    value: stats.assetStats.map { $0.images.formatted() } ?? "–",
                    label: String(localized: "照片")
                )
                Divider().frame(height: 24).opacity(0.5)
                heroMetric(
                    value: stats.assetStats.map { $0.videos.formatted() } ?? "–",
                    label: String(localized: "视频")
                )
                Divider().frame(height: 24).opacity(0.5)
                heroMetric(
                    value: Self.formatBytes(cacheBytes),
                    label: String(localized: "本地缓存")
                )
            }
        }
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : "0 MB"
    }

    private func refreshAll(showToast: Bool) async {
        LocalPending.shared.resetRemoteCache()
        async let r1: Void = timeline.reload()
        async let r2: Void = stats.load()
        async let r3: Int64 = Task.detached {
            Int64(OfflineStore.shared.bytes(.thumbnail) + OfflineStore.shared.bytes(.preview))
        }.value
        await r1; await r2
        cacheBytes = await r3
        stats.rebuildHeatmap(from: timeline.allLoaded)
        lastHeatmapVersion = timeline.version
        if showToast { app.toast(String(localized: "已刷新图库")) }
    }

    private func heroMetric(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var refreshToolbarButton: some View {
        Button {
            guard !refreshing else { return }
            refreshing = true
            Task {
                await refreshAll(showToast: true)
                refreshing = false
            }
        } label: {
            Group {
                if refreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .fontWeight(.semibold)
                }
            }
            .frame(width: 24, height: 24)
        }
        .disabled(refreshing)
        .accessibilityLabel(String(localized: "Aktualisieren"))
    }

    private var signOutToolbarButton: some View {
        Button(role: .destructive) {
            confirmSignOut = true
        } label: {
            Image(systemName: "rectangle.portrait.and.arrow.right")
                .fontWeight(.semibold)
                .foregroundStyle(.red)
        }
        .accessibilityLabel(String(localized: "Abmelden"))
    }
}

/// iOS 27 原生单色 SF Symbol 设置行标签（无彩色圆角底块，契合 Liquid Glass 风格）。
private struct SettingsRowLabel: View {
    let icon: String
    let title: String
    var tint: Color = .primary
    var titleColor: Color = .primary

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(tint)
                .frame(width: 24, alignment: .center)
            Text(title)
                .foregroundStyle(titleColor)
                .lineLimit(2)
        }
    }
}

private struct SettingsNavRow: View {
    let icon: String
    let title: String
    var value: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SettingsRowLabel(icon: icon, title: title)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                if let value, !value.isEmpty {
                    Text(value)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
    }
}
