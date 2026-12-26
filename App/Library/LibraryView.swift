import SwiftUI

/// Isolated observable state driving Library top-header fade & bottom-bar minimization at 120Hz
/// without invalidating `AppModel` / `RootView` or the photo grid.
@MainActor @Observable
final class LibraryChromeState {
    static let shared = LibraryChromeState()
    /// 1 = fully visible, 0 = fully hidden (smoothly follows finger scroll).
    var headerProgress: CGFloat = 1
    /// false = minimized `[icon] [search]` (default on entering home & scrolling down); true = shows `[年 | 月 | 全部]`.
    var bottomExpanded: Bool = false

    func enterLibrary() {
        headerProgress = 1
        bottomExpanded = false
    }

    func beginScroll() {
        if bottomExpanded {
            withAnimation(.spring(duration: 0.28, bounce: 0)) { bottomExpanded = false }
        }
    }

    func handleScrollDelta(_ dy: CGFloat, atBottom: Bool, atTop: Bool, locked: Bool) {
        if locked {
            if headerProgress < 1 { headerProgress = 1 }
            return
        }
        if atTop { return }
        if atBottom {
            if headerProgress < 1 {
                withAnimation(.spring(duration: 0.28, bounce: 0)) { headerProgress = 1 }
            }
            return
        }
        guard abs(dy) >= 0.25 else { return }
        // HomeRoll anchors newest photos at the bottom:
        // finger drags DOWN (dy < 0, looking at older photos) -> fade header OUT & minimize bottom bar
        // finger drags UP   (dy > 0, returning toward newer)  -> fade header IN  & expand bottom bar
        let next = min(1, max(0, headerProgress + dy / 88))
        if abs(next - headerProgress) > 0.002 {
            headerProgress = next
        }
        if dy < -2, bottomExpanded {
            withAnimation(.spring(duration: 0.28, bounce: 0)) { bottomExpanded = false }
        } else if dy > 2, next >= 0.6, !bottomExpanded {
            withAnimation(.spring(duration: 0.30, bounce: 0.08)) { bottomExpanded = true }
        }
    }

    func endScroll(locked: Bool) {
        if locked {
            withAnimation(.spring(duration: 0.28, bounce: 0)) { headerProgress = 1 }
            return
        }
        let target: CGFloat = headerProgress >= 0.45 ? 1 : 0
        if headerProgress != target {
            withAnimation(.spring(duration: 0.28, bounce: 0)) { headerProgress = target }
        }
    }

    func forceShowHeader() {
        withAnimation(.spring(duration: 0.28, bounce: 0)) { headerProgress = 1 }
    }
}

/// Native SwiftUI scroll observer for `MonthsList` and `YearsList` (iOS 26 API).
private struct LibraryScrollChromeModifier: ViewModifier {
    let active: Bool
    let locked: Bool
    @Environment(AppModel.self) private var app
    @State private var lastY: CGFloat?
    @State private var userScrolling = false

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase in
                guard active else { userScrolling = false; lastY = nil; return }
                let moving = (phase == .interacting || phase == .decelerating)
                if moving && !userScrolling {
                    userScrolling = true
                    app.tabsExpanded = false
                    LibraryChromeState.shared.beginScroll()
                } else if !moving && userScrolling {
                    userScrolling = false
                    lastY = nil
                    LibraryChromeState.shared.endScroll(locked: locked)
                }
            }
            .onScrollGeometryChange(for: ScrollMetrics.self) { g in
                let minY = -g.contentInsets.top
                let maxY = max(minY, g.contentSize.height + g.contentInsets.bottom - g.containerSize.height)
                return ScrollMetrics(y: g.contentOffset.y, minY: minY, maxY: maxY)
            } action: { _, m in
                guard active, userScrolling else { lastY = m.y; return }
                if let prev = lastY {
                    let atTop = m.y <= m.minY + 2
                    let atBottom = m.y >= m.maxY - 36
                    if !atTop && m.y <= m.maxY + 2 {
                        LibraryChromeState.shared.handleScrollDelta(m.y - prev, atBottom: atBottom, atTop: atTop, locked: locked)
                    }
                }
                lastY = min(max(m.y, m.minY), m.maxY)
            }
    }

    private struct ScrollMetrics: Equatable {
        let y: CGFloat
        let minY: CGFloat
        let maxY: CGFloat
    }
}

private extension View {
    func libraryScrollChrome(active: Bool, locked: Bool) -> some View {
        modifier(LibraryScrollChromeModifier(active: active, locked: locked))
    }
}

extension View {
    /// 滚动时收起底部悬浮导航栏（用于合集与个人中心，保持与图库一致的 iOS 27 交互）。
    func collapseTabsOnScroll(active: Bool = true) -> some View {
        modifier(CollapseTabsOnScrollModifier(active: active))
    }
}

private struct CollapseTabsOnScrollModifier: ViewModifier {
    let active: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.onScrollPhaseChange { _, phase in
            guard active, (phase == .interacting || phase == .decelerating), app.tabsExpanded else { return }
            withAnimation(BottomBar.motion) { app.tabsExpanded = false }
        }
    }
}

struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(TimelineStore.self) private var timeline
    @State private var monthsSubtitle = ""
    @State private var gridSubtitle = ""
    /// Monate/Jahre werden beim ersten Öffnen gebaut und danach wie das Raster nur ausgeblendet (GitHub #44)
    @State private var monthsBuilt = false
    @State private var yearsBuilt = false

    var body: some View {
        ZStack(alignment: .top) {
            // Das Raster bleibt bestehen und wird nur ausgeblendet: es jedes Mal neu aufzubauen (80 000 Kacheln) ließ
            // das Umschalten Jahre/Monate/Alle ruckeln (GitHub #37) – und so bleibt auch die Scrollposition erhalten
            AllGrid(subtitle: $gridSubtitle)
                .opacity(app.scale == .all ? 1 : 0)
                .allowsHitTesting(app.scale == .all)
                .accessibilityHidden(app.scale != .all)
            if monthsBuilt || app.scale == .months {
                MonthsList(subtitle: $monthsSubtitle)
                    .opacity(app.scale == .months ? 1 : 0)
                    .allowsHitTesting(app.scale == .months)
                    .accessibilityHidden(app.scale != .months)
                    .onAppear { monthsBuilt = true }
            }
            if yearsBuilt || app.scale == .years {
                YearsList()
                    .opacity(app.scale == .years ? 1 : 0)
                    .allowsHitTesting(app.scale == .years)
                    .accessibilityHidden(app.scale != .years)
                    .onAppear { yearsBuilt = true }
            }
            LibraryHeader(subtitle: app.scale == .all ? gridSubtitle : app.scale == .months ? monthsSubtitle : "")
        }
        .onAppear {
            if app.tab == .library {
                app.tabsExpanded = false
                LibraryChromeState.shared.enterLibrary()
            }
        }
        .onChange(of: app.selecting) { _, on in
            if on { LibraryChromeState.shared.forceShowHeader() }
        }
        .onChange(of: app.scale) { _, _ in
            LibraryChromeState.shared.forceShowHeader()
        }
        // Monate/Jahre kurz nach dem Start unsichtbar vorbauen: das erste Umschalten hakte sonst (GitHub #73)
        .task(id: timeline.buckets.isEmpty) {
            guard !timeline.buckets.isEmpty, !(monthsBuilt && yearsBuilt) else { return }
            try? await Task.sleep(for: .seconds(1.5))
            monthsBuilt = true; yearsBuilt = true
        }
        .overlay {
            if timeline.buckets.isEmpty {
                if timeline.loading { ProgressView().tint(Color.primary) }
                else if let e = timeline.error {
                    ContentUnavailableView {
                        Label(String(localized: "Server nicht erreichbar"), systemImage: "wifi.exclamationmark")
                    } description: { Text(e) } actions: {
                        Button(String(localized: "Erneut versuchen")) { Task { await timeline.reload() } }
                            .buttonStyle(.glassProminent)
                        // Ausweg statt Neuinstallation, wenn die Adresse nicht (mehr) stimmt
                        Button(String(localized: "Abmelden / anderer Server")) { app.signOut(timeline) }
                    }
                } else {
                    ContentUnavailableView(String(localized: "Noch keine Fotos"), systemImage: "photo.on.rectangle")
                }
            }
        }
    }
}

/// Großer Titel über den Fotos mit weichem Verlauf – wie in Apple Fotos (iOS 26).
struct LibraryHeader: View {
    let subtitle: String
    @Environment(AppModel.self) private var app
    @Environment(TimelineStore.self) private var timeline

    /// Wie Apple („2 Objekte synchronisieren …“): Backup bzw. fehlende Verbindung statt Datum.
    private var status: String? {
        let b = BackupEngine.shared
        if b.phase == .uploading, b.total > 0 { return String(localized: "\(b.total - b.finished) Objekte werden gesichert …") }
        if Connectivity.shared.serverOffline { return String(localized: "Offline – nur Vorschauen") }
        return nil
    }

    var body: some View {
        @Bindable var app = app
        let locked = app.selecting || status != nil || app.filter != .all
        let progress = locked ? CGFloat(1) : LibraryChromeState.shared.headerProgress
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Mediathek"))
                    .font(.system(size: 34, weight: .bold))
                    .lineLimit(1)
                Text(app.filter != .all ? L(app.filter.title) : status ?? subtitle)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .contentTransition(.numericText())
                    .animation(.default, value: subtitle)
            }
            .foregroundStyle(.primary)
            .shadow(color: Color.appBackground.opacity(0.7), radius: 8)
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                if app.selecting {
                    GlassEffectContainer {
                        HStack(spacing: 8) {
                            HStack(spacing: 0) {
                                Menu { libraryMenu } label: {
                                    Image(systemName: "line.3.horizontal.decrease").font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(.primary).frame(width: 46, height: 44).contentShape(.rect)
                                }
                                .accessibilityLabel(String(localized: "Filter"))
                                SelectionMenuButton()
                            }
                            .padding(.horizontal, 4)
                            .glassEffect(.regular.interactive(), in: .capsule)
                            Button { withAnimation(.snappy) { app.endSelection() } } label: {
                                Image(systemName: "xmark").font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(.primary).frame(width: 44, height: 44).contentShape(.rect)
                            }
                            .glassEffect(.regular.interactive(), in: .circle)
                            .accessibilityLabel(String(localized: "Abbrechen"))
                        }
                    }
                } else {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            BackupStatusButton { app.showBackup = true }
                            Menu { libraryMenu } label: {
                                Image(systemName: "line.3.horizontal.decrease")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(app.libraryCustomized ? Color.white : Color.primary)
                                    .frame(width: 44, height: 44)
                                    .background { if app.libraryCustomized { Circle().fill(.blue).padding(3) } }
                            }
                            .glassEffect(.regular.tint(Color.appBackground.opacity(0.22)).interactive(), in: .circle)
                            .accessibilityLabel(String(localized: "Filter"))
                            Button { withAnimation(.snappy) { app.selecting = true } } label: {
                                Text(String(localized: "Auswählen"))
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .fixedSize()
                                    .padding(.horizontal, 14)
                                    .frame(height: 44)
                            }
                            .glassEffect(.regular.tint(Color.appBackground.opacity(0.22)).interactive(), in: .capsule)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 2)
        .padding(.bottom, 16)
        .opacity(Double(progress))
        .offset(y: -(1 - progress) * 24)
        .allowsHitTesting(progress > 0.15)
    }

    /// Aufbau wie das Fotos-Menü: Sortierung, Darstellungsoptionen, Filter（设置/刷新/退出已统一收归个人中心）.
    @ViewBuilder private var libraryMenu: some View {
        @Bindable var app = app
        Picker(String(localized: "Sortierung"), selection: $app.sortByAdded) {
            Text(String(localized: "Nach zuletzt hinzugefügten Inhalten sortieren")).tag(true)
            Text(String(localized: "Nach Aufnahmedatum sortieren")).tag(false)
        }
        .pickerStyle(.inline)
        Menu {
            Button(String(localized: "Vergrößern"), systemImage: "plus.magnifyingglass") { step(-1) }.disabled(app.columns <= 1)
            Button(String(localized: "Verkleinern"), systemImage: "minus.magnifyingglass") { step(1) }.disabled(app.columns >= GridZoom.steps.last!)
            Toggle(isOn: $app.aspectGrid) { Label(String(localized: "Seitenverhältnisraster"), systemImage: "aspectratio") }
            Toggle(isOn: $app.autoplay) { Label(String(localized: "Videos & Live Photos automatisch abspielen"), systemImage: "play.square") }
            Toggle(isOn: $app.alwaysOriginal) { Label(String(localized: "Original immer anzeigen (HDR)"), systemImage: "sun.max") }
            Section(String(localized: "Anzeigen:")) {
                Toggle(isOn: $app.showScreenshots) { Label(String(localized: "Bildschirmfotos"), systemImage: "camera.viewfinder") }
                Toggle(isOn: $app.showShared) { Label(String(localized: "Mit dir geteilt"), systemImage: "person.2") }
            }
        } label: { Label(String(localized: "Darstellungsoptionen"), systemImage: "eye") }
        Menu {
            Picker(String(localized: "Filter"), selection: $app.filter) {
                ForEach(LibraryFilter.allCases) { f in Label(L(f.title), systemImage: f.icon).tag(f) }
            }
            .pickerStyle(.inline)
        } label: { Label(String(localized: "Filter"), systemImage: "line.3.horizontal.decrease.circle") }
    }

    private func step(_ dir: Int) {
        let steps = GridZoom.steps
        let i = steps.firstIndex(of: app.columns) ?? 1
        withAnimation(.snappy) { app.columns = steps[max(0, min(steps.count - 1, i + dir))] }
    }
}

/// 首页顶部云端备份状态图标 + 待同步数量角标（点击进入备份与离线页）。
private struct BackupStatusButton: View {
    let action: () -> Void
    private var engine: BackupEngine { BackupEngine.shared }

    private var pendingCount: Int {
        if engine.phase == .uploading, engine.total > 0 {
            return max(0, engine.total - engine.finished)
        }
        return max(0, engine.pending ?? 0)
    }

    private var badgeText: String? {
        guard pendingCount > 0 else { return nil }
        return pendingCount > 99 ? "99+" : "\(pendingCount)"
    }

    private var iconName: String {
        if engine.paused { return "pause.circle" }
        if !engine.enabled { return "icloud.slash" }
        if Connectivity.shared.serverOffline { return "wifi.slash" }
        switch engine.phase {
        case .scanning, .uploading: return "arrow.triangle.2.circlepath.icloud"
        case .failed: return "exclamationmark.icloud"
        default: return pendingCount > 0 ? "icloud.and.arrow.up" : "checkmark.icloud"
        }
    }

    private var iconColor: Color {
        if engine.paused || !engine.enabled { return .secondary }
        if Connectivity.shared.serverOffline { return .orange }
        switch engine.phase {
        case .scanning, .uploading: return .blue
        case .failed: return .orange
        default: return pendingCount > 0 ? .blue : .green
        }
    }

    private var uploadProgress: Double? {
        guard engine.phase == .uploading, engine.total > 0 else { return nil }
        return min(1, max(0, Double(engine.finished) / Double(engine.total)))
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: action) {
                ZStack {
                    if let p = uploadProgress {
                        Circle()
                            .stroke(Color.blue.opacity(0.25), lineWidth: 2.5)
                            .padding(3)
                        Circle()
                            .trim(from: 0, to: p)
                            .stroke(Color.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .padding(3)
                    }
                    Image(systemName: iconName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(iconColor)
                }
                .frame(width: 44, height: 44)
                .contentShape(.rect)
            }
            .glassEffect(.regular.tint(Color.appBackground.opacity(0.22)).interactive(), in: .circle)
            if let badge = badgeText {
                Text(badge)
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Capsule().fill(Color.blue))
                    .overlay(Capsule().stroke(Color.appBackground.opacity(0.8), lineWidth: 1.5))
                    .offset(x: 6, y: -4)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(pendingCount > 0 ? String(localized: "\(pendingCount) 张待同步") : String(localized: "云端备份状态"))
    }
}

/// 轻量顶部渐变遮罩（无毛玻璃材质开销），保证浅/深色下悬浮标题与按钮始终清晰可读。
struct TopBlur: View {
    var opacity: Double = 1
    var body: some View {
        LinearGradient(
            colors: [
                Color.appBackground.opacity(0.90 * opacity),
                Color.appBackground.opacity(0.62 * opacity),
                Color.appBackground.opacity(0.20 * opacity),
                .clear
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 145)
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
    }
}

struct BottomBlur: View {
    var body: some View { Color.clear.allowsHitTesting(false) }
}

// MARK: - Alle

struct AllGrid: View {
    @Binding var subtitle: String
    @Environment(AppModel.self) private var app
    @Environment(TimelineStore.self) private var timeline
    @State private var query = LibraryQuery()
    @State private var highlight: String?
    @State private var capsule = ""

    /// Durchgehendes Raster über alle Monate (wie Apple): geladene Fotos oder Platzhalter je Monat.
    /// Mit Filter/Sortierung: die gefilterte Liste (dafür wird alles geladen). Beides ist vorberechnet –
    /// bei 80 000 Objekten darf `body` keine Liste neu bauen.
    private var cells: [GridItemRef] { app.libraryCustomized ? query.cells : timeline.gridCells }
    private var cellIndex: [String: Int] { app.libraryCustomized ? query.index : timeline.gridIndex }

    /// Springt zu `app.revealID` und lässt die Kachel kurz aufleuchten.
    private func reveal() {
        guard let id = app.revealID else { return }
        Task { @MainActor in
            if cellIndex[id] == nil {
                await timeline.loadAll()
            }
            // Objekt liegt in einem Stapel und ist nicht die sichtbare Fassung → zur sichtbaren springen
            var target = id
            if cellIndex[id] == nil, let p = (try? await ImmichClient.shared.asset(id))?.stack?.primaryAssetId { target = p }
            guard let i = cellIndex[target] else { app.revealID = nil; return }
            try? await Task.sleep(for: .milliseconds(120))
            grid.scroll(to: i, anchor: .center)
            highlight = target
            app.revealID = nil
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation(.easeOut(duration: 0.5)) { highlight = nil }
        }
    }

    @State private var grid = GridController()
    /// Rahmen der Kachel, aus der die Einzelansicht aufzoomt (und in die sie beim Schließen zurückzoomt)
    @State private var zoomRect: CGRect?
    @Environment(\.zoomNamespace) private var zoomNS

    var body: some View {
        let items = cells
        let app = self.app, timeline = self.timeline, query = self.query
        PhotoGrid(items: items, columns: app.columns,
                  topInset: 120, controller: grid,
                  fit: app.aspectGrid, selection: app.selecting ? app.selected : nil, highlight: highlight,
                  hiddenID: app.viewer != nil ? app.zoomID : nil, me: app.userID,
                  onTop: { i in
                      guard i < items.count else { return }
                      let date: Date
                      switch items[i] {
                      case .asset(let a, _): date = app.sortByAdded ? (a.addedAt ?? a.date) : a.date
                      case .placeholder(let b, _): date = timeline.buckets.first(where: { $0.timeBucket == b })?.monthDate ?? .distantPast
                      }
                      // wie Apple: 5 Spalten = Tag, Monats-Stufe = „Okt 2026“, Jahres-Stufe = „2026“ (als Kapsel)
                      switch app.columns {
                      case GridZoom.steps.last!: subtitle = ""; capsule = String(Calendar.wall.component(.year, from: date))
                      case GridZoom.dense: subtitle = ""; capsule = Fmt.monthShortYear.string(from: date)
                      case 5: subtitle = Fmt.dayMonthYearShort.string(from: date); capsule = ""
                      default: subtitle = Fmt.monthYear.string(from: date); capsule = ""
                      }
                  },
                  onShow: { item in
                      switch item {
                      case .placeholder(let b, _): Task { await timeline.load(b) }
                      case .asset(_, let b): if !b.isEmpty { timeline.touch(b) }
                      }
                  },
                  onColumns: { c in app.columns = c },
                  onOpen: { i, rect in
                      guard i < items.count, case .asset(let a, _) = items[i] else { return }
                      zoomRect = rect
                      // Nur ±500 Fenster um das angetippte Foto aufbauen statt 5.000–80.000 Elemente zu kopieren
                      let lo = max(0, i - 500), hi = min(items.count - 1, i + 500)
                      var slice: [Asset] = []
                      slice.reserveCapacity(hi - lo + 1)
                      var startIndex = 0
                      for k in lo...hi {
                          if case .asset(let x, _) = items[k] {
                              if k == i { startIndex = slice.count }
                              slice.append(x)
                          }
                      }
                      app.open(slice, at: startIndex, from: rect, owner: "library")
                  },
                  onToggle: { app.toggle($0) },
                  onSelect: { app.selected = $0.filter { !$0.hasPrefix(LocalPending.prefix) } },
                  menu: { a in
                      a.isLocalOnly
                          ? AssetMenuUIKit.localContext(a, app: app, timeline: timeline)
                          : AssetMenuUIKit.context(a, app: app, timeline: timeline)
                  },
                  // nicht hinter der Einzelansicht oder in anderen Tabs weiterspielen (Akku, Leitung fürs Video vorn)
                  autoplay: app.autoplay && app.tab == .library && app.scale == .all && app.viewer == nil && app.memory == nil,
                  showsScrollIndicator: true,
                  scrubLabel: { i in
                      guard i < items.count else { return nil }
                      switch items[i] {
                      case .asset(let a, _): return Fmt.monthYear.string(from: app.sortByAdded ? (a.addedAt ?? a.date) : a.date)
                      case .placeholder(let b, _): return timeline.buckets.first { $0.timeBucket == b }.map { Fmt.monthYear.string(from: $0.monthDate) }
                      }
                  },
                  footer: nil,
                  onDragStart: {
                      if app.tabsExpanded { withAnimation(BottomBar.motion) { app.tabsExpanded = false } }
                      LibraryChromeState.shared.beginScroll()
                  },
                  onScrollDelta: { dy, atBottom, atTop in
                      let locked = app.selecting || app.filter != .all || Connectivity.shared.serverOffline
                          || (BackupEngine.shared.phase == .uploading && BackupEngine.shared.total > 0)
                      LibraryChromeState.shared.handleScrollDelta(dy, atBottom: atBottom, atTop: atTop, locked: locked)
                  },
                  onScrollEnd: {
                      let locked = app.selecting || app.filter != .all || Connectivity.shared.serverOffline
                          || (BackupEngine.shared.phase == .uploading && BackupEngine.shared.total > 0)
                      LibraryChromeState.shared.endScroll(locked: locked)
                  })
            .ignoresSafeArea()
            .overlay {
                // Quelle des Zoom-Übergangs: unsichtbar über der Kachel (UIKit-Kacheln können selbst keine sein)
                ZStack(alignment: .topLeading) {
                    if let r = zoomRect, !app.zoomID.isEmpty {
                        Color.clear.frame(width: r.width, height: r.height)
                            .zoomSource(app.zoomID, zoomNS)
                            .offset(x: r.minX, y: r.minY)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
            .overlay {
                if app.libraryCustomized {
                    if query.list == nil { ProgressView().tint(Color.primary) }
                    else if query.list?.isEmpty == true {
                        ContentUnavailableView(String(localized: "Keine Objekte"), systemImage: app.filter.icon,
                                               description: Text(String(localized: "Für „\(L(app.filter.title))“ gibt es nichts.")))
                    }
                }
            }
            .overlay(alignment: .bottom) {
                // wie Apples Filterleiste: sichtbar machen, dass nicht alles gezeigt wird, mit Ausschalter
                if app.filter != .all && !app.selecting {
                    Button { withAnimation(.snappy) { app.filter = .all } } label: {
                        HStack(spacing: 8) {
                            Image(systemName: app.filter.icon)
                            Text(String(localized: "Gefiltert: \(L(app.filter.title))")).font(.system(size: 15, weight: .semibold))
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16).frame(height: 40)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 74)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .overlay(alignment: .topLeading) {
                if !capsule.isEmpty {
                    Text(capsule).font(.system(size: 30, weight: .bold)).foregroundStyle(.primary)
                        .padding(.horizontal, 16).padding(.vertical, 6)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.leading, 14).padding(.top, 118)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .onAppear {
                if let t = app.scrollTarget, let first = items.firstIndex(where: { $0.bucket == t }) {
                    grid.scroll(to: first, anchor: .top); app.scrollTarget = nil
                }
                reveal()
            }
            // Raster bleibt im Hintergrund bestehen → Sprungziel aus Jahre/Monate beim Zurückwechseln anwenden
            .onChange(of: app.scale) { _, s in
                guard s == .all, let t = app.scrollTarget, let first = items.firstIndex(where: { $0.bucket == t }) else { return }
                grid.scroll(to: first, anchor: .top); app.scrollTarget = nil
            }
            .onChange(of: app.revealID) { reveal() }
            // In der Einzelansicht weitergewischt → Kachel dieses Fotos ins Bild holen, dorthin zurückzoomen
            .onChange(of: app.zoomID) { _, id in
                guard app.viewer != nil, app.zoomOwner == "library", let i = cellIndex[id] else { return }
                zoomRect = grid.frame(of: i, reveal: true)
                app.zoomRect = zoomRect
            }
            .onReceive(NotificationCenter.default.publisher(for: .scrollToNewest)) { _ in grid.scrollToEnd() }
            .task(id: query.key(app, timeline)) {
                if app.libraryCustomized { await query.refresh(app: app, timeline: timeline) }
            }
    }

}

/// Gefilterte/umsortierte Mediathek (Menü neben „Auswählen“).
@MainActor @Observable
final class LibraryQuery {
    var list: [Asset]? { didSet {
        cells = (list ?? []).map { .asset($0, bucket: "") }
        index = Dictionary(cells.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
    } }
    private(set) var cells: [GridItemRef] = []
    @ObservationIgnored private(set) var index: [String: Int] = [:]

    func key(_ app: AppModel, _ t: TimelineStore) -> String {
        "\(app.sortByAdded)|\(app.filter.rawValue)|\(app.showScreenshots)|\(app.showShared)|\(t.totalCount)|\(t.allLoaded.count)"
    }

    func refresh(app: AppModel, timeline: TimelineStore) async {
        await timeline.loadAll()
        var all = timeline.allLoaded
        func ids(_ c: Category) async -> Set<String> { Set(await CategoryLoader.load(c, timeline: timeline).map(\.id)) }
        if !app.showScreenshots { let shots = await ids(.screenshots); all.removeAll { shots.contains($0.id) } }
        if !app.showShared, !app.userID.isEmpty { all.removeAll { ($0.ownerId ?? app.userID) != app.userID } }
        switch app.filter {
        case .all: break
        case .favorites: all = all.filter(\.isFavorite)
        case .photos: all = all.filter(\.isImage)
        case .videos: all = all.filter(\.isVideo)
        // wie Fotos (REA: PhotosGridToggleLiveFilter / TogglePortraitFilter)
        case .livePhotos: let s = await ids(.livePhotos); all = all.filter { $0.isLivePhoto || s.contains($0.id) }
        case .portrait: let s = await ids(.portrait); all = all.filter { s.contains($0.id) }
        case .screenshots: let s = await ids(.screenshots); all = all.filter { s.contains($0.id) }
        case .edited: let s = await ids(.recentlyEdited); all = all.filter { s.contains($0.id) }
        case .shared: all = all.filter { $0.ownerId != nil && $0.ownerId != app.userID }
        case .notInAlbum:
            let inAlbum = Set(((try? await ImmichClient.shared.search(filter: ["hasAlbums": ["eq": true]], size: 100_000)) ?? []).map(\.id))
            all.removeAll { inAlbum.contains($0.id) }
        }
        if app.sortByAdded { all.sort { ($0.addedAt ?? $0.date) < ($1.addedAt ?? $1.date) } }
        list = all
    }
}

enum GridItemRef: Identifiable, Sendable {
    case asset(Asset, bucket: String)
    case placeholder(bucket: String, index: Int)
    var id: String {
        switch self {
        case .asset(let a, _): a.id
        case .placeholder(let b, let i): "\(b)#\(i)"
        }
    }
    var bucket: String {
        switch self {
        case .asset(_, let b), .placeholder(let b, _): b
        }
    }
}

struct GridCell: View {
    let asset: Asset
    var square = true
    /// Seitenverhältnisraster: ganzes Bild in der quadratischen Kachel (wie Apple).
    var fit = false
    /// nil = keine Auswahl aktiv
    var selected: Bool? = nil
    @Environment(\.zoomNamespace) private var zoomNS

    var body: some View {
        Color.clear
            .aspectRatio(square ? 1 : asset.ratio, contentMode: .fit)
            .overlay {
                if fit && square {
                    AssetThumb(id: asset.id, size: .thumbnail)
                        .aspectRatio(asset.ratio, contentMode: .fit)
                } else {
                    AssetThumb(id: asset.id, size: square ? .thumbnail : .preview)
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if asset.isVideo {
                    Text(Fmt.duration(asset.durationMs))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(radius: 3)
                        .padding(5)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if asset.isFavorite {
                    Image(systemName: "heart.fill").font(.system(size: 11)).foregroundStyle(.white)
                        .shadow(radius: 3).padding(5)
                }
            }
            .overlay {
                if selected == true { Color.white.opacity(0.25) }
            }
            .overlay(alignment: .bottomTrailing) {
                if selected == true {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.blue)
                        .shadow(radius: 2).padding(5)
                }
            }
            .contentShape(Rectangle())
            // wie die Mediathek (AssetCell): VoiceOver liest „Foto, 13. September 2026“ statt nur „Favorit“
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((asset.isVideo ? String(localized: "Video, ") : String(localized: "Foto, ")) + Fmt.dayLongMonthYear.string(from: asset.date))
            .accessibilityValue(asset.isFavorite ? String(localized: "Favorit") : "")
            .accessibilityAddTraits(selected == true ? [.isImage, .isSelected] : .isImage)
            .zoomSource(asset.id, zoomNS)
    }
}

/// Zoom-Übergang Raster → Einzelansicht (iOS 18+ Navigation-Transition).
private struct ZoomNamespaceKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }
extension EnvironmentValues {
    var zoomNamespace: Namespace.ID? {
        get { self[ZoomNamespaceKey.self] }
        set { self[ZoomNamespaceKey.self] = newValue }
    }
}
extension View {
    @ViewBuilder func zoomSource(_ id: String, _ ns: Namespace.ID?) -> some View {
        if let ns { matchedTransitionSource(id: id, in: ns) } else { self }
    }
}

// MARK: - Monate

struct MonthsList: View {
    @Binding var subtitle: String
    @Environment(AppModel.self) private var app
    @Environment(TimelineStore.self) private var timeline

    /// List (UICollectionView darunter) statt LazyVStack: springt auch bei 116 unterschiedlich hohen Monaten genau
    /// (LazyVStack verschätzte sich → schwarzer Schirm nach „Jahr antippen“). Jeder Tag ist eine eigene Zeile.
    var body: some View {
        ScrollViewReader { proxy in
            List {
                Color.clear.frame(height: 110).plainRow()
                // wie Apple: eine Karte je Monat (vorher Tageskarten je Ort, GitHub #73)
                ForEach(timeline.buckets) { b in
                    MonthRow(bucket: b, subtitle: $subtitle).id(b.timeBucket).plainRow()
                }
                Color.clear.frame(height: 16).id("ende").plainRow()
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .ignoresSafeArea()
            .libraryScrollChrome(active: app.scale == .months,
                                 locked: app.selecting || app.filter != .all || Connectivity.shared.serverOffline)
            .task { await arrive(proxy, first: true) }
            // bleibt im Hintergrund bestehen: beim Zurückkommen nur noch zum gewählten Jahr springen
            .onChange(of: app.scale) { _, s in
                guard s == .months, app.scrollTarget != nil else { return }
                Task { await arrive(proxy, first: false) }
            }
        }
    }
}

extension MonthsList {
    func arrive(_ proxy: ScrollViewProxy, first: Bool) async {
        if let t = app.scrollTarget {
            app.scrollTarget = nil
            await timeline.load(t)
            try? await Task.sleep(for: .milliseconds(50))
            proxy.scrollTo(t, anchor: .top)
            if let b = timeline.buckets.first(where: { $0.timeBucket == t }) {
                subtitle = String(Calendar.wall.component(.year, from: b.monthDate))
            }
            return
        }
        guard first, !timeline.buckets.isEmpty else { return }
        for b in timeline.buckets.suffix(2) { await timeline.load(b.timeBucket) }
        try? await Task.sleep(for: .milliseconds(50))
        proxy.scrollTo("ende", anchor: .bottom)
    }
}

private extension View {
    func plainRow() -> some View {
        listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
}

/// Eine Monatskarte: Titelfotos der größten Tage, Monat, Orte und Anzahl; Tippen springt in „Alle“ zu diesem Monat.
struct MonthRow: View {
    let bucket: TimeBucket
    @Binding var subtitle: String
    @Environment(AppModel.self) private var app
    @Environment(TimelineStore.self) private var timeline

    var body: some View {
        Button {
            app.scrollTarget = bucket.timeBucket
            withAnimation(.snappy) { app.scale = .all }
        } label: { MonthCard(bucket: bucket) }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .onAppear {
            timeline.touch(bucket.timeBucket)
            subtitle = String(Calendar.wall.component(.year, from: bucket.monthDate))
        }
        .task { if timeline.assets(bucket.timeBucket) == nil { await timeline.load(bucket.timeBucket) } }
    }
}

struct MonthCard: View {
    let bucket: TimeBucket
    @Environment(TimelineStore.self) private var timeline

    var body: some View {
        let days = timeline.days(in: bucket.timeBucket)
        // Titelbilder: die Tage mit den meisten Aufnahmen (wie Apples Monatskarten), in Datumsfolge
        let keys = days.sorted { $0.assets.count > $1.assets.count }.prefix(3).sorted { $0.day < $1.day }.map(\.keyAsset)
        let places = Dictionary(grouping: days.compactMap(\.place), by: { $0 }).sorted { $0.value.count > $1.value.count }.prefix(2).map(\.key)
        HStack(spacing: 2) {
            if let first = keys.first { AssetThumb(id: first.id, size: .preview) } else { Color.appFill }
            if keys.count == 3 {
                VStack(spacing: 2) { ForEach(keys.dropFirst()) { a in AssetThumb(id: a.id) } }
                    .frame(width: 118)
            }
        }
        .frame(height: 230)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Fmt.monthYear.string(from: bucket.monthDate)).font(.system(size: 24, weight: .bold))
                Text((places.isEmpty ? "" : places.joined(separator: ", ") + " · ") + String(localized: "\(bucket.count) Objekte"))
                    .font(.system(size: 13, weight: .semibold)).opacity(0.85).lineLimit(1)
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.5), radius: 8)
            .padding(18)
        }
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

// MARK: - Jahre

struct YearsList: View {
    @Environment(AppModel.self) private var app
    @Environment(TimelineStore.self) private var timeline
    @State private var width: CGFloat = 390

    var body: some View {
        // iPad: zwei Spalten statt bildschirmbreiter Karten (GitHub #47); Reihen von oben, das neueste Jahr unten rechts
        let n = width > 700 ? 2 : 1
        let years = timeline.years
        let rows = stride(from: 0, to: years.count, by: n).map { Array(years[$0..<min($0 + n, years.count)]) }
        ScrollView {
            // nur ~12 Karten → normaler VStack: LazyVStack + Anker unten landete hinter dem Inhalt (schwarzer Schirm)
            VStack(spacing: 16) {
                Color.clear.frame(height: 100)
                ForEach(rows, id: \.self) { row in
                    HStack(spacing: 16) {
                        ForEach(row, id: \.self) { y in
                            Button {
                                app.scrollTarget = timeline.buckets(inYear: y).first?.timeBucket
                                withAnimation(.snappy) { app.scale = .months }
                            } label: { YearCard(year: y) }
                            .buttonStyle(.plain)
                        }
                        if row.count < n { Color.clear.frame(maxWidth: .infinity) }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .defaultScrollAnchor(.bottom)
        .scrollIndicators(.hidden)
        .ignoresSafeArea()
        .libraryScrollChrome(active: app.scale == .years,
                             locked: app.selecting || app.filter != .all || Connectivity.shared.serverOffline)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

struct YearCard: View {
    let year: Int
    @Environment(TimelineStore.self) private var timeline

    var body: some View {
        let months = timeline.buckets(inYear: year)
        // Titelbild: neuestes Foto mit Vorschau (fehlt sie noch auf dem Server oder offline, wäre die Karte grau)
        let key = months.reversed().lazy.compactMap { timeline.assets($0.timeBucket)?.last(where: { $0.isImage && ImageCache.shared.hash($0.id) != nil }) }.first
            ?? months.reversed().lazy.compactMap { timeline.assets($0.timeBucket)?.last(where: \.isImage) }.first
        ZStack {
            if let key { AssetThumb(id: key.id, size: .preview) } else { Color.appFill }
        }
        .frame(height: 300)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(alignment: .topLeading) {
            Text(String(year))
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.5), radius: 8)
                .padding(20)
        }
        .task {
            for m in months.reversed() {
                await timeline.load(m.timeBucket)
                if timeline.assets(m.timeBucket)?.contains(where: { $0.isImage && ImageCache.shared.hash($0.id) != nil }) == true { break }
            }
        }
    }
}

extension View {
    /// Langes Drücken: große Vorschau + Menü wie in Fotos.
    func assetContextMenu(_ a: Asset, enabled: Bool = true, onRemove: @escaping () -> Void = {}) -> some View {
        modifier(AssetContextMenu(asset: a, enabled: enabled, onRemove: onRemove))
    }
}

private struct AssetContextMenu: ViewModifier {
    let asset: Asset
    let enabled: Bool
    let onRemove: () -> Void
    @Environment(AppModel.self) private var app
    func body(content: Content) -> some View {
        if enabled {
            content.contextMenu {
                AssetMenu(assets: [asset], style: .context, present: { app.sheet = $0 }, onDelete: onRemove)
            } preview: {
                AssetThumb(id: asset.id, size: .preview)
                    .aspectRatio(asset.ratio, contentMode: .fit)
                    .frame(width: 360, height: 360 / max(0.5, min(2, asset.ratio)))
            }
        } else { content }
    }
}
