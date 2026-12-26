import SwiftUI

struct RootView: View {
    @State private var backupConsent = false
    @State private var startupTasks: [Task<Void, Never>] = []
    /// 已访问过的 Tab 常驻内存（仅隐藏不销毁），切换图库/精选集/我的零重建零卡顿并保留滚动位置。
    @State private var visitedTabs: Set<Tab> = [.library]
    @Environment(AppModel.self) private var app
    @Environment(TimelineStore.self) private var timeline
    @Namespace private var zoom
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var app = app
        ZStack {
            Color.appBackground.ignoresSafeArea()
            LibraryView()
                .opacity(app.tab == .library ? 1 : 0)
                .allowsHitTesting(app.tab == .library)
                .accessibilityHidden(app.tab != .library)
            if visitedTabs.contains(.collections) {
                CollectionsView()
                    .opacity(app.tab == .collections ? 1 : 0)
                    .allowsHitTesting(app.tab == .collections)
                    .accessibilityHidden(app.tab != .collections)
            }
            if visitedTabs.contains(.profile) {
                SettingsView(embedded: true)
                    .opacity(app.tab == .profile ? 1 : 0)
                    .allowsHitTesting(app.tab == .profile)
                    .accessibilityHidden(app.tab != .profile)
            }
        }
        .environment(\.zoomNamespace, zoom)
        .overlay(alignment: .bottom) {
            if !app.showSearch && app.viewer == nil && app.albumOverlay == nil {
                Group {
                    if app.selecting { SelectionBar() } else { BottomBar() }
                }
                // iPad: Leiste nicht über die ganze Breite ziehen (GitHub #47)
                .frame(maxWidth: 600)
                .padding(.horizontal, 22)
                .padding(.bottom, 4)
            }
        }
        .overlay {
            if let req = app.albumOverlay {
                AlbumDetailOverlay(request: req)
                    .id(req.id)
                    .zIndex(20)
            }
        }
        .overlay(alignment: .top) { VStack { BusyBadge(); ToastBadge() } }
        .actionSheets($app.sheet)
        .sheet(isPresented: $app.showSettings) { SettingsView() }
        .sheet(isPresented: $app.showBackup) { BackupView() }
        .sheet(isPresented: Binding(get: { backupConsent }, set: { if !$0 { backupConsent = false } })) { BackupConsentView() }
        .task {
            if timeline.buckets.isEmpty { await timeline.showCached() }
            startupTasks.forEach { $0.cancel() }
            startupTasks = [
                Task { await ImmichClient.shared.prepareVideo() },
                Task { await LockedFolder.lock() },   // falls die App mit offenem gesperrten Ordner beendet wurde
                Task { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled { await UpdateCheck.shared.run() } }
            ]
            var reloaded = false
            if let me = try? await ImmichClient.shared.me() {
                app.userID = me.id; app.userName = me.name; reloaded = await timeline.setUser(me.id)
            }
            if !reloaded { await timeline.reload() }
            #if DEBUG
            if ProcessInfo.processInfo.environment["FOTOS_BACKUP_NOW"] != nil, BackupEngine.shared.needsConsent { BackupEngine.shared.consent(true) }
            #endif
            if BackupEngine.shared.needsConsent { backupConsent = true }
            LocalPending.shared.timeline = timeline
            LibraryWatcher.shared.start()
            LocalPending.shared.refresh()
            BackupEngine.shared.runIfDue()
            WidgetFeeder.syncAccess()
            OfflineSync.shared.timeline = timeline
            // Widgets füllen, wenn die Zeitleiste steht (leise im Hintergrund)
            startupTasks.append(Task {
                try? await Task.sleep(for: .seconds(12))
                if !Task.isCancelled { await WidgetFeeder.update(timeline: timeline) }
            })
            OfflineSync.shared.kick()
            #if DEBUG
            if ProcessInfo.processInfo.environment["FOTOS_BACKUP_NOW"] != nil { BackupEngine.shared.start() }
            if let d = ProcessInfo.processInfo.environment["FOTOS_BACKUP_DEMO"] { BackupEngine.shared.demo(d) }
            if let startTab = ProcessInfo.processInfo.environment["FOTOS_START_TAB"] {
                switch startTab {
                case "collections": app.tab = .collections; app.tabsExpanded = false
                case "profile": app.tab = .profile; app.tabsExpanded = false
                default: break
                }
            }
            #endif
        }
        .onChange(of: app.tab, initial: true) { _, newTab in
            visitedTabs.insert(newTab)
            app.endSelection()
            if newTab == .library { LibraryChromeState.shared.enterLibrary() }
        }
        .onDisappear {
            startupTasks.forEach { $0.cancel() }
            startupTasks.removeAll()
        }
        .onChange(of: perfScreen, initial: true) { _, s in PerfLog.setScreen(s) }
        .onChange(of: phase) { _, p in
            // erst nachladen, wenn das Konto feststeht (beim Start erledigt das .task)
            if p == .active, !app.userID.isEmpty {
                LibraryWatcher.shared.start(); LocalPending.shared.refresh()
                BackupEngine.shared.runIfDue(); Task { await timeline.reload(); OfflineSync.shared.kick() }
            }
            // wie Fotos: geschützte Alben sperren sich wieder, sobald die App in den Hintergrund geht
            guard p == .background else { return }
            BackupEngine.shared.schedule()
            OfflineSync.shared.stop()
            Task { await MemoryNotifications.schedule(timeline: timeline); await WidgetFeeder.update(timeline: timeline) }
            app.privateUnlocked = false
            Task { await LockedFolder.lock() }   // Immich-Sitzung wieder sperren (GitHub #68)
            if app.viewer?.assets.contains(where: { $0.isHidden || $0.isLocked || $0.trashedAt != nil }) == true { app.viewer = nil }
        }
        .fullScreenCover(item: $app.viewer) { req in
            // ohne Apples Zoom-Übergang: der verkleinerte das Raster dahinter (weiße Ränder, GitHub #63);
            // das Foto fliegt selbst aus seiner Kachel bzw. die Ansicht blendet ein
            ViewerView(assets: req.assets, start: req.index, from: req.from, sharedContext: req.sharedContext)
                .preferredColorScheme(.dark)   // Fotos-Ansicht und Editor bleiben auch im hellen Modus dunkel
                // durchsichtig: beim Wischen nach unten scheint das Raster durch, wie in Fotos (GitHub #63);
                // den schwarzen Grund zeichnet der Viewer selbst und blendet ihn beim Ziehen aus
                .presentationBackground(.clear)
        }
        .fullScreenCover(isPresented: $app.showSearch) { SearchView() }
        // neue Version auf GitHub (GitHub #76)
        .alert(String(localized: "HomeRoll \(UpdateCheck.shared.available?.version ?? "") ist da"),
               isPresented: Binding(get: { UpdateCheck.shared.available != nil && app.viewer == nil }, set: { if !$0 { UpdateCheck.shared.available = nil } })) {
            Button(String(localized: "Zur Version")) { UIApplication.shared.open(UpdateCheck.page); UpdateCheck.shared.available = nil }
            Button(String(localized: "Diese Version überspringen")) { UpdateCheck.shared.skip() }
            Button(String(localized: "Später"), role: .cancel) { UpdateCheck.shared.available = nil }
        } message: {
            Text(UpdateCheck.summary(UpdateCheck.shared.available?.notes ?? ""))
        }
        // Tippen aufs Widget: homeroll://memory/<id> bzw. homeroll://asset/<id>
        .onOpenURL { open($0) }
        .onReceive(NotificationCenter.default.publisher(for: .openFotosURL)) { n in if let u = n.object as? URL { open(u) } }
        .fullScreenCover(item: $app.memory) { MemoryPlayer(memory: $0).preferredColorScheme(.dark) }
    }

    private func open(_ url: URL) {
            guard url.scheme == "homeroll" else { return }
            app.viewer = nil; app.showSearch = false; app.showSettings = false; app.memory = nil
            app.tabsExpanded = false
            if url.host == "backup" {
                app.showBackup = true
                return
            }
            guard let id = url.pathComponents.dropFirst().first else { return }
            if url.host == "album" || url.host == "person" {
                let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "name" }?.value ?? ""
                app.tab = .collections
                Task {
                    let albums = (try? await ImmichClient.shared.albums()) ?? []
                    let dto = albums.first { $0.id == id }
                    let title = name.isEmpty ? (dto?.albumName ?? "") : name
                    if url.host == "album" {
                        app.openAlbum(AlbumRef(id: id, name: title), info: dto)
                    } else {
                        app.pendingRoute = .person(PersonRef(id: id, name: title))
                    }
                }
                return
            }
            if url.host == "memory", let m = MemoryCenter.shared.items.first(where: { $0.id == id }) { app.memory = m }
            else if url.host == "asset" {
                // wie Apple: Foto direkt öffnen (mit den Nachbarn aus der Mediathek zum Weiterwischen)
                Task {
                    await timeline.loadAll()
                    // war schon ein Foto offen: erst schließen lassen, sonst bleibt die alte Einzelansicht stehen
                    try? await Task.sleep(for: .milliseconds(450))
                    let all = timeline.allLoaded
                    if let i = all.firstIndex(where: { $0.id == id }) { app.open(all, at: i) }
                    else if let dto = try? await ImmichClient.shared.asset(id) { app.open([dto.asset], at: 0) }
                }
            }
    }
}

extension RootView {
    /// Für das Leistungsprotokoll: wo man gerade ist.
    private var perfScreen: String {
        if app.viewer != nil { return "Einzelansicht" }
        if app.showSearch { return "Suche" }
        if app.memory != nil { return "Rückblick" }
        if app.tab == .collections { return "Sammlungen" }
        if app.tab == .profile { return "Profil" }
        return app.scale == .all ? "Mediathek \(app.columns) Spalten" : "Mediathek \(app.scale.rawValue)"
    }
}

private extension View {
    /// Während ein Foto darüber gezogen wird, nach 0,6 s zum Tab `to` wechseln (Ablegen selbst passiert nicht hier).
    func springLoaded(to tab: Tab, hovering: Binding<Tab?>) -> some View {
        modifier(SpringLoad(tab: tab, hovering: hovering))
    }
}

private struct SpringLoad: ViewModifier {
    let tab: Tab
    @Binding var hovering: Tab?
    @Environment(AppModel.self) private var app
    @State private var hoverTask: Task<Void, Never>?
    func body(content: Content) -> some View {
        content
            .background { GeometryReader { g in Color.clear.preference(key: SpringFrames.self, value: [tab: g.frame(in: .global)]) } }
            .onPreferenceChange(SpringFrames.self) { f in SpringLoadWindow.shared.frames.merge(f) { $1 } }
            .background { SpringLoadWindow.Attach() }
            .onAppear {
                SpringLoadWindow.shared.onHover = { t in
                    hovering = t
                    hoverTask?.cancel(); hoverTask = nil
                    guard let t else { return }
                    hoverTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(600))
                        guard !Task.isCancelled, hovering == t, app.tab != t else { return }
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.snappy) { app.tab = t; app.tabsExpanded = false }
                    }
                }
            }
            .onDisappear {
                hoverTask?.cancel(); hoverTask = nil
                SpringLoadWindow.shared.frames[tab] = nil
            }
    }
}

private struct SpringFrames: PreferenceKey {
    static let defaultValue: [Tab: CGRect] = [:]
    static func reduce(value: inout [Tab: CGRect], nextValue: () -> [Tab: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// Ablegeziel am Fenster: UIKit nimmt es nur, wenn unter dem Finger kein anderes Ziel annimmt (Alben bleiben
/// Ziele). Liegt der Finger über einem Tab-Knopf, meldet es den Tab – abgelegt wird hier nie.
@MainActor
final class SpringLoadWindow: NSObject, UIDropInteractionDelegate {
    static let shared = SpringLoadWindow()
    var frames: [Tab: CGRect] = [:]
    var onHover: (Tab?) -> Void = { _ in }
    private weak var window: UIWindow?
    private var current: Tab?

    func attach(to w: UIWindow) {
        guard window !== w else { return }
        window = w
        w.addInteraction(UIDropInteraction(delegate: self))
    }
    private func report(_ t: Tab?) { guard t != current else { return }; current = t; onHover(t) }

    nonisolated func dropInteraction(_ i: UIDropInteraction, canHandle s: UIDropSession) -> Bool { s.localDragSession != nil }
    nonisolated func dropInteraction(_ i: UIDropInteraction, sessionDidUpdate s: UIDropSession) -> UIDropProposal {
        // UIDropProposal.init ist im neuen SDK auf den Main Actor beschränkt → hier drinnen erzeugen
        MainActor.assumeIsolated {
            if let w = window {
                let p = s.location(in: w)
                report(frames.first { $0.value.insetBy(dx: -8, dy: -8).contains(p) }?.key)
            }
            return UIDropProposal(operation: .cancel)
        }
    }
    nonisolated func dropInteraction(_ i: UIDropInteraction, sessionDidExit s: UIDropSession) { MainActor.assumeIsolated { report(nil) } }
    nonisolated func dropInteraction(_ i: UIDropInteraction, sessionDidEnd s: UIDropSession) { MainActor.assumeIsolated { report(nil) } }

    struct Attach: UIViewRepresentable {
        func makeUIView(context: Context) -> V { V() }
        func updateUIView(_ v: V, context: Context) {}
        final class V: UIView {
            override func didMoveToWindow() { super.didMoveToWindow(); if let window { SpringLoadWindow.shared.attach(to: window) } }
        }
    }
}

/// Schwebende Glasleiste unten – ein einzelner, durchgehend morphender Liquid-Glass-Container
/// (58×58 圆钮 ↔ 242×58 胶囊，等高零跳动，内容与容器采用非对称渐隐渐现时序，丝滑可打断).
struct BottomBar: View {
    static let barHeight: CGFloat = 58
    static let expandedWidth: CGFloat = 242
    static let expandMotion = Animation.spring(duration: 0.42, bounce: 0.12)
    static let collapseMotion = Animation.spring(duration: 0.36, bounce: 0.0)
    /// 保持兼容旧调用处：默认走无回弹的顺滑收起曲线。
    static let motion = collapseMotion

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Federnde Tabs wie bei Apple (UITabBar springLoaded): gezogenes Foto kurz über dem Tab halten → Tab wechselt.
    @State private var hovering: Tab?
    @State private var capsuleExpanded = false
    @State private var showTabContent = false
    @State private var showMinimizedIcon = true
    @State private var highlightedTab: Tab = .library
    @State private var collapseTask: Task<Void, Never>?
    @State private var idleTask: Task<Void, Never>?

    private var minimizedIcon: String {
        switch app.tab {
        case .library: "photo.on.rectangle.angled"
        case .collections: "square.stack.fill"
        case .profile: "person.crop.circle.fill"
        }
    }

    private var minimizedLabel: String {
        switch app.tab {
        case .library: String(localized: "Mediathek")
        case .collections: String(localized: "Sammlungen")
        case .profile: String(localized: "我的")
        }
    }

    private var currentWidth: CGFloat {
        capsuleExpanded ? Self.expandedWidth : Self.barHeight
    }

    var body: some View {
        let chrome = LibraryChromeState.shared
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                morphingTabCapsule
                if !capsuleExpanded && app.tab == .library && chrome.bottomExpanded {
                    ScaleSwitcher()
                        .frame(height: Self.barHeight)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.90, anchor: .leading)),
                            removal: .opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.90, anchor: .leading))
                        ))
                } else {
                    Spacer(minLength: 0)
                }
                Button { app.showSearch = true } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: Self.barHeight, height: Self.barHeight)
                        .contentShape(Circle())
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(String(localized: "Suchen"))
            }
            .animation(reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.34, bounce: 0.06), value: chrome.bottomExpanded)
        }
        .onAppear {
            highlightedTab = app.tab
            capsuleExpanded = app.tabsExpanded
            showTabContent = app.tabsExpanded
            showMinimizedIcon = !app.tabsExpanded
            if app.tabsExpanded { scheduleIdleCollapse() }
        }
        .onChange(of: app.tab) { _, t in
            if highlightedTab != t { highlightedTab = t }
        }
        .onChange(of: app.tabsExpanded) { _, expanded in
            animate(expanded: expanded)
        }
    }

    private var morphingTabCapsule: some View {
        ZStack(alignment: .leading) {
            TabSwitcher(selected: highlightedTab, onSelect: selectTab)
                .frame(width: Self.expandedWidth, height: Self.barHeight)
                .opacity(showTabContent ? 1 : 0)
                .scaleEffect(showTabContent ? 1 : (reduceMotion ? 1 : 0.92), anchor: .leading)
                .allowsHitTesting(capsuleExpanded)
                .accessibilityHidden(!capsuleExpanded)

            Button {
                expandTabs()
            } label: {
                Image(systemName: minimizedIcon)
                    .font(.system(size: 22, weight: .medium))
                    .symbolRenderingMode(app.tab == .library ? .multicolor : .hierarchical)
                    .foregroundStyle(.blue)
                    .frame(width: Self.barHeight, height: Self.barHeight)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(showMinimizedIcon ? 1 : 0)
            .scaleEffect(showMinimizedIcon ? 1 : (reduceMotion ? 1 : 0.72))
            .allowsHitTesting(!capsuleExpanded)
            .accessibilityLabel(minimizedLabel)
            .accessibilityHidden(capsuleExpanded)
        }
        .frame(width: currentWidth, height: Self.barHeight, alignment: .leading)
        .clipShape(Capsule())
        .glassEffect(.regular.interactive(), in: .capsule)
        .springLoaded(to: app.tab == .collections ? .library : .collections, hovering: $hovering)
    }

    private func expandTabs() {
        cancelTimers()
        highlightedTab = app.tab
        app.tabsExpanded = true
        scheduleIdleCollapse()
    }

    private func selectTab(_ t: Tab) {
        cancelTimers()
        let changed = (app.tab != t)
        if changed {
            // 1. 先让选中胶囊在展开的导航栏内顺滑滑动到位
            withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.24, bounce: 0.08)) {
                highlightedTab = t
            }
            collapseTask = Task { @MainActor in
                // 2. 留出轻微间隔让选中胶囊先动起来（已常驻的 Tab 切换为 0ms 无卡顿）
                try? await Task.sleep(for: .milliseconds(45))
                guard !Task.isCancelled else { return }
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) { app.tab = t }
                // 3. 短暂视觉确认后再无回弹收拢胶囊
                try? await Task.sleep(for: .milliseconds(175))
                guard !Task.isCancelled else { return }
                app.tabsExpanded = false
            }
        } else {
            app.tabsExpanded = false
        }
    }

    private func animate(expanded: Bool) {
        guard expanded != capsuleExpanded else { return }
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.16)) {
                capsuleExpanded = expanded
                showTabContent = expanded
                showMinimizedIcon = !expanded
            }
            return
        }
        if expanded {
            // 展开：图标先快速退场 → 胶囊向右舒展 → 文字在空间足够时柔和淡入
            withAnimation(.easeOut(duration: 0.13)) {
                showMinimizedIcon = false
            }
            withAnimation(Self.expandMotion) {
                capsuleExpanded = true
            }
            withAnimation(.easeOut(duration: 0.22).delay(0.08)) {
                showTabContent = true
            }
            scheduleIdleCollapse()
        } else {
            // 收起：文字先快速退场（杜绝挤压裁剪）→ 胶囊无回弹平滑收拢 → 图标柔和浮现
            cancelTimers()
            withAnimation(.easeOut(duration: 0.09)) {
                showTabContent = false
            }
            withAnimation(Self.collapseMotion) {
                capsuleExpanded = false
            }
            withAnimation(.easeOut(duration: 0.20).delay(0.11)) {
                showMinimizedIcon = true
            }
        }
    }

    private func scheduleIdleCollapse() {
        idleTask?.cancel()
        idleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, app.tabsExpanded else { return }
            app.tabsExpanded = false
        }
    }

    private func cancelTimers() {
        collapseTask?.cancel(); collapseTask = nil
        idleTask?.cancel(); idleTask = nil
    }
}

private struct ScaleSwitcher: View {
    @Environment(AppModel.self) private var app
    @Namespace private var sel
    var body: some View {
        HStack(spacing: 0) {
            ForEach(LibraryScale.allCases) { s in
                Button {
                    // wie Apple: „Alle“ erneut antippen springt zum Neuesten ganz unten
                    if s == .all && app.scale == .all { NotificationCenter.default.post(name: .scrollToNewest, object: nil) }
                    withAnimation(.snappy(duration: 0.25)) { app.scale = s }
                } label: {
                    Text(L(s.rawValue))
                        .font(.system(size: 17, weight: app.scale == s ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        // Text mit Innenabstand IN der Zelle: so passt das fette „Months“ immer in die Markierung
                        // (vorher füllte der Text die ganze Zelle, die Markierung war 4 pt schmaler – GitHub #44)
                        .padding(.horizontal, 10)
                        // minWidth 0: alle drei gleich breit (GitHub #37)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 50)
                        .background {
                            if app.scale == s {
                                Capsule().fill(Color.primary.opacity(0.16))
                                    .matchedGeometryEffect(id: "sel", in: sel)
                                    .padding(.vertical, 4).padding(.horizontal, 2)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 58)
    }
}

private struct TabSwitcher: View {
    let selected: Tab
    let onSelect: (Tab) -> Void
    @Namespace private var sel
    var body: some View {
        HStack(spacing: 0) {
            item(.library, "photo.on.rectangle.angled", String(localized: "Mediathek"))
            item(.collections, "square.stack.fill", String(localized: "Sammlungen"))
            item(.profile, "person.crop.circle.fill", String(localized: "我的"))
        }
        .padding(4)
    }

    private func item(_ t: Tab, _ icon: String, _ title: String) -> some View {
        let on = selected == t
        return Button {
            onSelect(t)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 20, weight: .medium))
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(on ? Color.blue : Color.primary)
            .frame(width: 78, height: 50)
            .background {
                if on { Capsule().fill(Color.primary.opacity(0.14)).matchedGeometryEffect(id: "tabsel", in: sel) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Kleine Glas-Kapsel oben, solange etwas vorbereitet wird (Teilen, Sichern …).
struct BusyBadge: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if let text = app.busy {
            HStack(spacing: 10) {
                ProgressView().tint(.white)
                Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            }
            .padding(.horizontal, 18).frame(height: 44)
            .glassEffect(.regular.tint(.black.opacity(0.45)), in: .capsule)   // auf hellen Fotos lesbar
            .padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}


extension Notification.Name {
    static let notFeaturedChanged = Notification.Name("notFeaturedChanged")
    static let scrollToNewest = Notification.Name("scrollToNewest")
    static let openFotosURL = Notification.Name("openFotosURL")
    static let personThumbChanged = Notification.Name("personThumbChanged")
}
