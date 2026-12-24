import SwiftUI
import UIKit

/// 统一设置中心：账户与服务器（含真实头像）、外观与浏览、备份与离线、搜索默认模式、诊断与更新、关于。
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(TimelineStore.self) private var timeline
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var checkUpdates = UpdateCheck.enabled
    @State private var perfLogEnabled = PerfLog.enabled
    @State private var showBackup = false
    @State private var confirmSignOut = false
    @State private var confirmClearCache = false
    @State private var cacheBytes: Int64 = 0

    private var systemIsDark: Bool {
        _ = colorScheme
        let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen
        return (screen?.traitCollection.userInterfaceStyle ?? UITraitCollection.current.userInterfaceStyle) == .dark
    }

    private var serverHostText: String {
        guard let url = ImmichClient.shared.baseURL else { return String(localized: "Nicht angemeldet") }
        return url.absoluteString
    }

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            List {
                // 1. 账户与服务器
                Section {
                    HStack(spacing: 14) {
                        UserAvatar(id: app.userID, name: app.userName, size: 52)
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

                    Button(role: .destructive) {
                        confirmSignOut = true
                    } label: {
                        Label(String(localized: "Abmelden"), systemImage: "rectangle.portrait.and.arrow.right")
                    }
                } header: {
                    Text("账户与服务器")
                }

                // 2. 外观与浏览
                Section {
                    Picker(selection: $app.theme) {
                        ForEach(AppTheme.allCases) { t in
                            Label(t.title, systemImage: t.icon).tag(t)
                        }
                    } label: {
                        Label(String(localized: "Erscheinungsbild", table: "Theme"), systemImage: "circle.lefthalf.filled")
                    }

                    if app.theme == .auto {
                        HStack {
                            Text(systemIsDark ? String(localized: "Gerade: Dunkel", table: "Theme")
                                              : String(localized: "Gerade: Hell", table: "Theme"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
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
                } footer: {
                    Text(String(localized: "„Automatisch“ folgt der Einstellung deines iPhones und wechselt mit ihr zwischen Hell und Dunkel. Hell und Dunkel gelten dauerhaft, egal was das iPhone vorgibt.", table: "Theme"))
                }

                // 3. 搜索偏好
                Section {
                    Picker(selection: $app.searchMode) {
                        ForEach(SearchMode.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    } label: {
                        Label("默认搜索模式", systemImage: "magnifyingglass")
                    }
                } header: {
                    Text(String(localized: "Suchen"))
                } footer: {
                    Text("默认使用“全部”同时搜索照片文字（OCR）与智能画面；也可随时在搜索页顶部一键切换。")
                }

                // 4. 备份与离线缓存
                Section {
                    Button {
                        showBackup = true
                    } label: {
                        HStack {
                            Label(String(localized: "Backup & Offline"), systemImage: "arrow.triangle.2.circlepath.icloud")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(BackupEngine.shared.enabled ? String(localized: "Backup ist aktiv") : String(localized: "Backup ist aus"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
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
                    Text(String(localized: "Backup & Offline"))
                }

                // 5. 性能诊断与更新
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

                // 6. 关于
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
            .navigationTitle(String(localized: "Einstellungen", table: "Theme"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Fertig", table: "Theme")) { dismiss() }.bold()
                }
            }
            .sheet(isPresented: $showBackup) { BackupView() }
            .task {
                cacheBytes = await Task.detached {
                    Int64(OfflineStore.shared.bytes(.thumbnail) + OfflineStore.shared.bytes(.preview))
                }.value
            }
            .confirmationDialog(String(localized: "Abmelden"), isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button(String(localized: "Abmelden"), role: .destructive) {
                    app.signOut(timeline)
                    dismiss()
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
        }
        .presentationDetents([.large])
    }
}
