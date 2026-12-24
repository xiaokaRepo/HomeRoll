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
    @State private var showBackup = false
    @State private var showShared = false
    @State private var showDuplicates = false
    @State private var showLargeVideos = false
    @State private var showLocked = false
    @State private var refreshing = false
    @State private var confirmSignOut = false
    @State private var confirmClearCache = false
    @State private var confirmClearSearch = false
    @State private var cacheBytes: Int64 = 0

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
                // 1. 账户名片
                Section {
                    accountHeroCard
                        .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
                }

                // 2. 存储与离线
                Section("存储与离线") {
                    SettingsNavRow(
                        icon: "icloud.and.arrow.up.fill",
                        tint: .blue,
                        title: String(localized: "Backup & Offline"),
                        value: backupSummary
                    ) { showBackup = true }

                    SettingsNavRow(
                        icon: "person.2.fill",
                        tint: .indigo,
                        title: String(localized: "Geteilte Mediathek")
                    ) { showShared = true }

                    HStack(spacing: 12) {
                        SettingsRowLabel(
                            icon: "internaldrive.fill",
                            tint: .gray,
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
                                icon: "trash.fill",
                                tint: .red,
                                title: String(localized: "Offline-Speicher leeren"),
                                titleColor: .red
                            )
                            Spacer(minLength: 8)
                            if cacheBytes > 0 {
                                Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                // 3. 图库管理
                Section("图库管理") {
                    SettingsNavRow(
                        icon: "square.on.square.fill",
                        tint: .teal,
                        title: String(localized: "Duplikate")
                    ) { showDuplicates = true }

                    SettingsNavRow(
                        icon: "film.fill",
                        tint: .purple,
                        title: String(localized: "Große Videos")
                    ) { showLargeVideos = true }

                    SettingsNavRow(
                        icon: "lock.fill",
                        tint: .gray,
                        title: String(localized: "Gesperrter Ordner")
                    ) { showLocked = true }
                }

                // 4. 显示与浏览
                Section("显示与浏览") {
                    HStack(spacing: 12) {
                        SettingsRowLabel(
                            icon: "circle.lefthalf.filled",
                            tint: .indigo,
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
                            tint: .blue,
                            title: String(localized: "Nach zuletzt hinzugefügten Inhalten sortieren")
                        )
                    }
                    Toggle(isOn: $app.aspectGrid) {
                        SettingsRowLabel(
                            icon: "aspectratio.fill",
                            tint: .teal,
                            title: String(localized: "Seitenverhältnisraster")
                        )
                    }
                    Toggle(isOn: $app.autoplay) {
                        SettingsRowLabel(
                            icon: "play.fill",
                            tint: .green,
                            title: String(localized: "Videos & Live Photos automatisch abspielen")
                        )
                    }
                    Toggle(isOn: $app.alwaysOriginal) {
                        SettingsRowLabel(
                            icon: "sun.max.fill",
                            tint: .orange,
                            title: String(localized: "Original immer anzeigen (HDR)")
                        )
                    }
                    Toggle(isOn: $app.showScreenshots) {
                        SettingsRowLabel(
                            icon: "camera.viewfinder",
                            tint: .pink,
                            title: String(localized: "Bildschirmfotos")
                        )
                    }
                    Toggle(isOn: $app.showShared) {
                        SettingsRowLabel(
                            icon: "person.2.crop.square.stack.fill",
                            tint: .cyan,
                            title: String(localized: "Mit dir geteilt")
                        )
                    }
                }

                // 5. 搜索
                Section {
                    HStack(spacing: 12) {
                        SettingsRowLabel(
                            icon: "magnifyingglass",
                            tint: .blue,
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
                            tint: .orange,
                            title: String(localized: "清空搜索历史")
                        )
                    }
                    .buttonStyle(.plain)
                } header: {
                    Text(String(localized: "Suchen"))
                }

                // 6. 诊断与更新
                Section("诊断与更新") {
                    Toggle(isOn: $perfLogEnabled) {
                        SettingsRowLabel(
                            icon: "gauge.with.dots.needle.33percent",
                            tint: .green,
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
                                tint: .blue,
                                title: String(localized: "Leistungsprotokoll teilen")
                            )
                        }
                        Button {
                            PerfLog.clear()
                        } label: {
                            SettingsRowLabel(
                                icon: "xmark.circle.fill",
                                tint: .red,
                                title: String(localized: "Protokoll leeren"),
                                titleColor: .red
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Toggle(isOn: $checkUpdates) {
                        SettingsRowLabel(
                            icon: "arrow.down.circle.fill",
                            tint: .blue,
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
                        SettingsRowLabel(icon: "info.circle.fill", tint: .gray, title: String(localized: "版本"))
                        Spacer(minLength: 8)
                        Text(verbatim: "HomeRoll \(AppInfo.version)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 12) {
                        SettingsRowLabel(icon: "server.rack", tint: .gray, title: String(localized: "服务器"))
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
            .listSectionSpacing(20)
            .contentMargins(.bottom, embedded ? 80 : 20, for: .scrollContent)
            .collapseTabsOnScroll(active: embedded)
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
            .sheet(isPresented: $showBackup) { BackupView() }
            .sheet(isPresented: $showShared) { SharedLibraryView() }
            .sheet(isPresented: $showDuplicates) { NavigationStack { DuplicatesScreen() } }
            .sheet(isPresented: $showLargeVideos) { NavigationStack { LargeVideosScreen() } }
            .sheet(isPresented: $showLocked) {
                NavigationStack { LockGate(title: Category.lockedFolder.title) { LockedFolderScreen() } }
            }
            .task {
                cacheBytes = await Task.detached {
                    Int64(OfflineStore.shared.bytes(.thumbnail) + OfflineStore.shared.bytes(.preview))
                }.value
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
        HStack(spacing: 16) {
            UserAvatar(id: app.userID, name: app.userName, size: 60)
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
                }
                if timeline.totalCount > 0 {
                    Text(String(localized: "\(timeline.totalCount.formatted()) Objekte auf deinem Server"))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var refreshToolbarButton: some View {
        Button {
            guard !refreshing else { return }
            refreshing = true
            Task {
                await timeline.reload()
                refreshing = false
                app.toast(String(localized: "已刷新图库"))
            }
        } label: {
            if refreshing {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "arrow.clockwise")
                    .fontWeight(.semibold)
            }
        }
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

/// iOS 系统设置风格的圆角彩色 SF Symbol 图标徽章。
private struct SettingsIcon: View {
    let name: String
    let tint: Color

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(tint.gradient)
            )
    }
}

private struct SettingsRowLabel: View {
    let icon: String
    let tint: Color
    let title: String
    var titleColor: Color = .primary

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(name: icon, tint: tint)
            Text(title)
                .foregroundStyle(titleColor)
                .lineLimit(2)
        }
    }
}

private struct SettingsNavRow: View {
    let icon: String
    let tint: Color
    let title: String
    var value: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SettingsRowLabel(icon: icon, tint: tint, title: title)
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
        .buttonStyle(.plain)
    }
}
