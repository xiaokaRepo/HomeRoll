import SwiftUI
import UIKit

/// 个人中心 / 统一设置中心：可作为底部「我的」Tab 内嵌展示，也可作为 Sheet 弹出。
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
        return url.absoluteString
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
                // 1. 账户与服务器
                Section {
                    HStack(spacing: 14) {
                        UserAvatar(id: app.userID, name: app.userName, size: 56)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.userName.isEmpty ? "HomeRoll" : app.userName)
                                .font(.headline)
                            Text(serverHostText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if timeline.totalCount > 0 {
                                Text(String(localized: "\(timeline.totalCount.formatted()) Objekte auf deinem Server"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)

                    Button {
                        guard !refreshing else { return }
                        refreshing = true
                        Task {
                            await timeline.reload()
                            refreshing = false
                            app.toast(String(localized: "已刷新图库"))
                        }
                    } label: {
                        HStack {
                            Label(String(localized: "Aktualisieren"), systemImage: "arrow.clockwise")
                                .foregroundStyle(.primary)
                            Spacer()
                            if refreshing { ProgressView().controlSize(.small) }
                        }
                    }

                    Button {
                        showShared = true
                    } label: {
                        HStack {
                            Label(String(localized: "Geteilte Mediathek"), systemImage: "person.2")
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Button(role: .destructive) {
                        confirmSignOut = true
                    } label: {
                        Label(String(localized: "Abmelden"), systemImage: "rectangle.portrait.and.arrow.right")
                    }
                } header: {
                    Text("账户与服务器")
                }

                // 2. 存储与离线
                Section {
                    Button {
                        showBackup = true
                    } label: {
                        HStack {
                            Label(String(localized: "Backup & Offline"), systemImage: "arrow.triangle.2.circlepath.icloud")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(backupSummary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Picker(selection: $sync.previewLimitGB) {
                        Text(String(localized: "Keine")).tag(-1)
                        Text("2 GB").tag(2)
                        Text("10 GB").tag(10)
                        Text("30 GB").tag(30)
                        Text(String(localized: "Alle")).tag(0)
                    } label: {
                        Label(String(localized: "Große Vorschauen höchstens"), systemImage: "internaldrive")
                    }

                    Button(role: .destructive) {
                        confirmClearCache = true
                    } label: {
                        HStack {
                            Label(String(localized: "Offline-Speicher leeren"), systemImage: "trash")
                            Spacer()
                            if cacheBytes > 0 {
                                Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("存储与离线")
                }

                // 3. 图库管理
                Section {
                    Button {
                        showDuplicates = true
                    } label: {
                        HStack {
                            Label(String(localized: "Duplikate"), systemImage: "square.on.square")
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Button {
                        showLargeVideos = true
                    } label: {
                        HStack {
                            Label(String(localized: "Große Videos"), systemImage: "externaldrive")
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Button {
                        showLocked = true
                    } label: {
                        HStack {
                            Label(String(localized: "Gesperrter Ordner"), systemImage: "lock.rectangle.stack")
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Button {
                        Task {
                            await timeline.reload()
                            app.toast(String(localized: "已重新同步索引"))
                        }
                    } label: {
                        Label(String(localized: "重新同步索引"), systemImage: "arrow.triangle.2.circlepath")
                            .foregroundStyle(.primary)
                    }
                } header: {
                    Text("图库管理")
                }

                // 4. 显示与浏览
                Section {
                    Picker(selection: $app.theme) {
                        ForEach(AppTheme.allCases) { t in
                            Label(t.title, systemImage: t.icon).tag(t)
                        }
                    } label: {
                        Label(String(localized: "Erscheinungsbild", table: "Theme"), systemImage: "circle.lefthalf.filled")
                    }

                    Toggle(isOn: $app.sortByAdded) {
                        Label(String(localized: "Nach zuletzt hinzugefügten Inhalten sortieren"), systemImage: "arrow.up.arrow.down")
                    }
                    Toggle(isOn: $app.aspectGrid) {
                        Label(String(localized: "Seitenverhältnisraster"), systemImage: "aspectratio")
                    }
                    Toggle(isOn: $app.autoplay) {
                        Label(String(localized: "Videos & Live Photos automatisch abspielen"), systemImage: "play.square")
                    }
                    Toggle(isOn: $app.alwaysOriginal) {
                        Label(String(localized: "Original immer anzeigen (HDR)"), systemImage: "sun.max")
                    }
                    Toggle(isOn: $app.showScreenshots) {
                        Label(String(localized: "Bildschirmfotos"), systemImage: "camera.viewfinder")
                    }
                    Toggle(isOn: $app.showShared) {
                        Label(String(localized: "Mit dir geteilt"), systemImage: "person.2")
                    }
                } header: {
                    Text("显示与浏览")
                }

                // 5. 搜索
                Section {
                    Picker(selection: $app.searchMode) {
                        ForEach(SearchMode.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    } label: {
                        Label("默认搜索模式", systemImage: "magnifyingglass")
                    }

                    Button(role: .destructive) {
                        confirmClearSearch = true
                    } label: {
                        Label("清空搜索历史", systemImage: "clock.badge.xmark")
                    }
                } header: {
                    Text(String(localized: "Suchen"))
                } footer: {
                    Text("默认使用“全部”同时搜索照片文字（OCR）与智能画面；也可随时在搜索页顶部一键切换。")
                }

                // 6. 诊断与更新
                Section {
                    Toggle(isOn: $perfLogEnabled) {
                        Label(String(localized: "Leistungsprotokoll"), systemImage: "gauge.with.dots.needle.33percent")
                    }
                    .onChange(of: perfLogEnabled) { _, on in
                        PerfLog.enabled = on
                        if on { PerfLog.start() }
                    }

                    if FileManager.default.fileExists(atPath: PerfLog.url.path) {
                        ShareLink(item: PerfLog.url) {
                            Label(String(localized: "Leistungsprotokoll teilen"), systemImage: "square.and.arrow.up")
                        }
                        Button(String(localized: "Protokoll leeren"), role: .destructive) {
                            PerfLog.clear()
                        }
                    }

                    Toggle(String(localized: "Auf neue Versionen hinweisen"), isOn: $checkUpdates)
                        .onChange(of: checkUpdates) { _, on in
                            UpdateCheck.enabled = on
                            if on { Task { await UpdateCheck.shared.run(force: true) } }
                        }
                } header: {
                    Text("诊断与更新")
                } footer: {
                    Text("性能日志默认关闭以避免后台监听线程耗电；需要排查卡顿时再临时开启。")
                }

                // 7. 关于
                Section {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text(verbatim: "HomeRoll \(AppInfo.version)")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("服务器")
                        Spacer()
                        Text(verbatim: ImmichClient.shared.baseURL?.scheme?.uppercased() ?? "-")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("关于")
                }
            }
            .contentMargins(.bottom, embedded ? 100 : 16, for: .scrollContent)
            .navigationTitle(embedded ? String(localized: "我的") : String(localized: "Einstellungen", table: "Theme"))
            .navigationBarTitleDisplayMode(embedded ? .large : .inline)
            .toolbar {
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
}
