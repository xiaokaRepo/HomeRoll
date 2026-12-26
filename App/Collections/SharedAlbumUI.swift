import Photos
import SwiftUI

/// 共享相册成员模型（来自 Immich `/api/albums` 的 `albumUsers`）
struct AlbumMember: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let role: String
}

/// 记录 2 列共享相册网格中每张圆角卡片的实时窗口坐标，供查看器飞入/飞回任意第 N 张卡片使用。
@MainActor @Observable
final class SharedAlbumFrames {
    var frames: [String: CGRect] = [:]
}

/// 传递给 `ViewerView` 的共享相册上下文（控制上传者顶栏、Save/删除底栏以及圆角飞入/飞回动画）。
struct SharedViewerContext {
    let albumID: String
    let members: [AlbumMember]
    let sourceCornerRadius: CGFloat
    let frameForID: @MainActor (String) -> CGRect?
    let onRemoveFromAlbum: @MainActor (String) -> Void
}

/// 内存缓存每个共享相册最近 3 张预览图 ID（用于扇形堆叠封面，避免重复请求）。
@MainActor @Observable
final class SharedAlbumPreviewCache {
    static let shared = SharedAlbumPreviewCache()
    private var cache: [String: [String]] = [:]
    private var inFlight = Set<String>()

    func ids(for albumID: String, fallback: String?) -> [String] {
        if let list = cache[albumID], !list.isEmpty { return list }
        if let fallback { return [fallback] }
        return []
    }

    func loadIfNeeded(albumID: String) async {
        guard cache[albumID] == nil, !inFlight.contains(albumID) else { return }
        inFlight.insert(albumID)
        defer { inFlight.remove(albumID) }
        if let items = try? await ImmichClient.shared.search(
            filter: ["albumIds": ["any": [albumID]]],
            size: 3,
            order: "desc"
        ) {
            cache[albumID] = items.map(\.id)
        }
    }

    func invalidate(_ albumID: String? = nil) {
        if let albumID { cache[albumID] = nil }
        else { cache.removeAll() }
    }
}

/// 重叠圆形成员头像 + `+N` 角标。
struct MemberAvatarStack: View {
    let members: [AlbumMember]
    var size: CGFloat = 26
    var borderColor: Color = Color.appBackground
    var maxShown: Int = 3

    var body: some View {
        let shown = Array(members.prefix(maxShown))
        let overflow = members.count - shown.count
        HStack(spacing: -size * 0.28) {
            ForEach(shown) { m in
                UserAvatar(id: m.id, name: m.name, size: size)
                    .overlay(Circle().stroke(borderColor, lineWidth: 2))
            }
            if overflow > 0 {
                Text("+\(overflow)")
                    .font(.system(size: max(10, size * 0.42), weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, size * 0.34)
                    .padding(.trailing, 2)
            }
        }
    }
}

/// Potluck 风格扇形堆叠共享相册卡片（用于「精选集 → 相簿」）。
struct SharedAlbumCard: View {
    let album: AlbumDTO
    var width: CGFloat = 196
    @State private var previews: [String] = []
    @Environment(\.colorScheme) private var scheme

    private var cardBg: Color {
        scheme == .dark ? Color(white: 0.14) : Color(white: 0.965)
    }

    private var members: [AlbumMember] { album.memberList }

    var body: some View {
        let ids = previews.isEmpty
            ? SharedAlbumPreviewCache.shared.ids(for: album.id, fallback: album.albumThumbnailAssetId)
            : previews

        VStack(spacing: 8) {
            fannedThumbs(ids)
                .frame(height: 90)
                .padding(.top, 4)

            VStack(spacing: 2) {
                Text(album.albumName)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(album.assetCount == 1 ? String(localized: "1 个项目") : String(localized: "\(album.assetCount) 个项目"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if !members.isEmpty {
                MemberAvatarStack(members: members, size: 22, borderColor: cardBg)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: width)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(cardBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.06), radius: 8, x: 0, y: 3)
        .task(id: album.id) {
            await SharedAlbumPreviewCache.shared.loadIfNeeded(albumID: album.id)
            previews = SharedAlbumPreviewCache.shared.ids(for: album.id, fallback: album.albumThumbnailAssetId)
        }
    }

    private func fannedThumbs(_ ids: [String]) -> some View {
        let slots: [(dx: CGFloat, dy: CGFloat, angle: Double, z: Double)] = [
            (-35, 5, -11, 1),
            (35, 5, 11, 2),
            (0, -2, 0, 3),
        ]
        let orderedIDs: [String] = {
            if ids.count >= 3 { return [ids[1], ids[2], ids[0]] }
            if ids.count == 2 { return [ids[1], ids[0], ids[0]] }
            if let only = ids.first { return [only, only, only] }
            return []
        }()
        return ZStack {
            if orderedIDs.isEmpty {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.appFill)
                    .frame(width: 64, height: 78)
                    .overlay {
                        Image(systemName: "person.2.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.secondary)
                    }
            } else {
                ForEach(0..<min(3, orderedIDs.count), id: \.self) { i in
                    let s = slots[i]
                    let isSingle = ids.count == 1 && i < 2
                    AssetThumb(id: orderedIDs[i], size: .thumbnail)
                        .frame(width: 64, height: 78)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.white.opacity(0.9), lineWidth: 1.5)
                        )
                        .shadow(color: .black.opacity(0.15), radius: 6, x: 0, y: 3)
                        .opacity(isSingle ? 0.55 : 1)
                        .rotationEffect(.degrees(s.angle))
                        .offset(x: s.dx, y: s.dy)
                        .zIndex(s.z)
                }
            }
        }
    }
}

/// Potluck 风格 2 列圆角共享相册详情页（带右下角珊瑚粉 `+` 上传按钮与动态卡片坐标追踪）。
struct SharedAlbumView: View {
    let ref: AlbumRef
    let initialInfo: AlbumDTO?

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var info: AlbumDTO?
    @State private var assets: [Asset]?
    @State private var loadingRest = false
    @State private var loadGeneration = 0
    @State private var frames = SharedAlbumFrames()
    @State private var gridID = UUID().uuidString
    @State private var picker = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var showMap = false
    @State private var markers: [MapMarkerDTO] = []

    private var name: String { info?.albumName ?? initialInfo?.albumName ?? ref.name }
    private var members: [AlbumMember] { (info ?? initialInfo)?.memberList ?? [] }
    private var ascending: Bool { ((info ?? initialInfo)?.order ?? "desc") == "asc" }
    private var sorted: [Asset] {
        (assets ?? []).sorted { ascending ? $0.date < $1.date : $0.date > $1.date }
    }
    private var countText: String {
        let n = (loadingRest ? (info ?? initialInfo)?.assetCount : nil) ?? assets?.count ?? 0
        return n == 1 ? String(localized: "1 个项目") : String(localized: "\(n) 个项目")
    }

    private let cornerRadius: CGFloat = 20

    var body: some View {
        let list = sorted
        ZStack(alignment: .bottomTrailing) {
            Color.appBackground.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // 顶部留出固定导航栏高度
                    Color.clear.frame(height: 52)

                    // 大标题 + 数量 + 成员头像组
                    HStack(alignment: .bottom, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name)
                                .font(.system(size: 32, weight: .bold))
                                .lineLimit(2)
                            Text(countText)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        if !members.isEmpty {
                            MemberAvatarStack(members: members, size: 30, borderColor: Color.appBackground)
                                .padding(.bottom, 4)
                        }
                    }
                    .padding(.horizontal, 18)

                    if assets == nil {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 240)
                    } else if list.isEmpty {
                        ContentUnavailableView {
                            Label(name, systemImage: "person.2.crop.square.stack")
                        } description: {
                            Text(String(localized: "Dieses Album ist leer."))
                        } actions: {
                            Button(String(localized: "Fotos hinzufügen")) { picker = true }
                                .buttonStyle(.glassProminent)
                        }
                        .padding(.top, 40)
                    } else {
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10)
                            ],
                            spacing: 10
                        ) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                                Button {
                                    openViewer(list, at: i)
                                } label: {
                                    sharedTile(a)
                                }
                                .buttonStyle(TilePressStyle())
                                .contextMenu {
                                    Button(String(localized: "保存到相册"), systemImage: "square.and.arrow.down") {
                                        Task { await SharedAlbumSave.save(a, app: app) }
                                    }
                                    Button(String(localized: "Teilen"), systemImage: "square.and.arrow.up") {
                                        Task { await ShareService.share([a.id], app: app) }
                                    }
                                    Divider()
                                    Button(String(localized: "Aus Album entfernen"), systemImage: "minus.circle", role: .destructive) {
                                        Task {
                                            await AlbumActions.remove(ref.id, [a.id])
                                            withAnimation(.snappy) { assets?.removeAll { $0.id == a.id } }
                                            SharedAlbumPreviewCache.shared.invalidate(ref.id)
                                            app.toast(String(localized: "Aus Album entfernt"))
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 110)
            }
            .scrollIndicators(.hidden)

            // 顶部导航栏
            VStack {
                topBar(list)
                    .padding(.bottom, 12)
                    .background(alignment: .top) {
                        LinearGradient(
                            colors: [
                                Color.appBackground,
                                Color.appBackground.opacity(0.90),
                                .clear
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                    }
                Spacer()
            }

            // 右下角珊瑚粉 `+` 添加照片悬浮按钮
            Button { picker = true } label: {
                Image(systemName: "plus")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 58, height: 58)
                    .background(Circle().fill(Color(red: 1.0, green: 0.34, blue: 0.45)))
                    .shadow(color: Color(red: 1.0, green: 0.34, blue: 0.45).opacity(0.38), radius: 12, x: 0, y: 6)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 20)
            .padding(.bottom, 96)
            .accessibilityLabel(String(localized: "Fotos hinzufügen"))
        }
        .toolbar(.hidden, for: .navigationBar)
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .albumsChanged)) { _ in
            SharedAlbumPreviewCache.shared.invalidate(ref.id)
            Task { await load() }
        }
        .sheet(isPresented: $picker) {
            PhotoPicker(exclude: Set((assets ?? []).map(\.id))) { ids in
                Task {
                    await AlbumActions.add(ref.id, ids)
                    SharedAlbumPreviewCache.shared.invalidate(ref.id)
                }
                app.toast(ids.count == 1 ? String(localized: "1 Objekt hinzugefügt") : String(localized: "\(ids.count) Objekte hinzugefügt"))
            }
        }
        .alert(String(localized: "Album umbenennen"), isPresented: $renaming) {
            TextField(String(localized: "Titel"), text: $newName)
            Button(String(localized: "Sichern")) { let n = newName; Task { await AlbumActions.rename(ref.id, n) } }
            Button(String(localized: "Abbrechen"), role: .cancel) {}
        }
        .confirmationDialog(
            String(localized: "Möchtest du das Album „\(name)“ wirklich löschen?"),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Album löschen"), role: .destructive) {
                guard !deleting else { return }
                deleting = true
                Task {
                    defer { deleting = false }
                    do {
                        try await ImmichClient.shared.deleteAlbum(ref.id)
                        AlbumActions.changed()
                        app.toast(String(localized: "Album gelöscht"))
                        dismiss()
                    } catch {
                        app.toast(String(localized: "Hat nicht geklappt"))
                    }
                }
            }
        } message: {
            Text(String(localized: "Die Fotos und Videos bleiben in deiner Mediathek."))
        }
        .navigationDestination(isPresented: $showMap) { MapScreen(markers: markers) }
    }

    private func sharedTile(_ a: Asset) -> some View {
        Color.appFill
            .aspectRatio(0.82, contentMode: .fit)
            .overlay {
                AssetThumb(id: a.id, size: .thumbnail)
                    .scaledToFill()
            }
            .overlay(alignment: .bottomTrailing) {
                if a.isVideo, let ms = a.durationMs {
                    Text(Fmt.duration(ms))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.black.opacity(0.55)))
                        .padding(8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .opacity(app.viewer != nil && app.zoomID == a.id && app.zoomOwner == gridID ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { rect in
                frames.frames[a.id] = rect
            }
    }

    private func topBar(_ list: [Asset]) -> some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel(String(localized: "Zurück"))

            Spacer()

            Button {
                let next = ascending ? "desc" : "asc"
                Task {
                    try? await ImmichClient.shared.updateAlbum(ref.id, ["order": next])
                    info?.order = next
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel(ascending ? String(localized: "Älteste zuerst") : String(localized: "Neueste zuerst"))

            Menu {
                Button(String(localized: "Fotos hinzufügen"), systemImage: "plus") { picker = true }
                if !list.isEmpty {
                    Button(String(localized: "Diashow"), systemImage: "play.rectangle") { app.sheet = .slideshow(list) }
                }
                Button(String(localized: "Karte"), systemImage: "map") {
                    Task {
                        markers = (try? await ImmichClient.shared.albumMarkers(ref.id)) ?? []
                        showMap = true
                    }
                }
                Button(String(localized: "Album umbenennen"), systemImage: "pencil") {
                    newName = name
                    renaming = true
                }
                Divider()
                Button(String(localized: "Album löschen"), systemImage: "trash", role: .destructive) {
                    confirmDelete = true
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel(String(localized: "Mehr"))
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private func openViewer(_ list: [Asset], at index: Int) {
        let a = list[index]
        let ctx = SharedViewerContext(
            albumID: ref.id,
            members: members,
            sourceCornerRadius: cornerRadius,
            frameForID: { id in frames.frames[id] },
            onRemoveFromAlbum: { id in
                withAnimation(.snappy) { assets?.removeAll { $0.id == id } }
                SharedAlbumPreviewCache.shared.invalidate(ref.id)
            }
        )
        app.openShared(list, at: index, from: frames.frames[a.id], owner: gridID, context: ctx)
    }

    private func load() async {
        loadGeneration += 1
        let gen = loadGeneration
        Task {
            if let found = (try? await ImmichClient.shared.albums())?.first(where: { $0.id == ref.id }),
               gen == loadGeneration {
                info = found
            }
        }
        if assets == nil { loadingRest = true }
        defer { if gen == loadGeneration { loadingRest = false } }
        var fresh: [Asset] = []
        var shown = false
        do {
            try await ImmichClient.shared.searchStream(
                filter: ["albumIds": ["any": [ref.id]]],
                order: ascending ? "asc" : "desc"
            ) { page in
                guard gen == loadGeneration else { return }
                fresh += page.map(\.asset)
                if assets == nil || shown { assets = fresh; shown = true }
            }
            if gen == loadGeneration { assets = fresh }
        } catch {
            if gen == loadGeneration, assets == nil { assets = [] }
        }
    }
}

private struct TilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// 将共享相册里的原图/视频保存到 iPhone 系统相册。
@MainActor
enum SharedAlbumSave {
    static func save(_ a: Asset, app: AppModel) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            app.toast(String(localized: "请在系统设置中允许添加到相册"))
            return false
        }
        guard let url = ImmichClient.shared.originalURL(a.id, edited: true) else { return false }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("save-\(UUID().uuidString).\(a.isVideo ? "mov" : "jpg")")
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            let data = try await ImmichClient.shared.data(url)
            try data.write(to: temp)
            try await PHPhotoLibrary.shared().performChanges {
                if a.isVideo {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: temp)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: temp)
                }
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return true
        } catch {
            app.toast(String(localized: "保存失败"))
            return false
        }
    }
}
