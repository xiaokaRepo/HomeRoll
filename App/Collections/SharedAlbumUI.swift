import Photos
import SwiftUI

/// 共享相册/相簿成员模型（来自 Immich `/api/albums` 的 `albumUsers`）
struct AlbumMember: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let role: String
}

/// 单个相簿卡片上 3 张扇形封面的精确未旋转屏幕坐标，供「卡片 → 双列网格」3 图飞散展开/收拢使用。
struct AlbumCardSlot: Sendable {
    let assetID: String
    let rect: CGRect      // 未旋转的原始卡片大小与中心点（global 坐标）
    let angle: Double     // -11°, +11°, 0°
    let zIndex: Double
}

struct AlbumCardSource: Sendable {
    let albumID: String
    let slots: [AlbumCardSlot]   // 按 [左(-11°), 右(+11°), 中(0°)] 对应网格 slot 0, 1, 2
}

/// RootView 级覆盖层打开请求（绕开 NavigationStack 推入动画，实现原生 Potluck 3 图扇形飞散/收拢）。
struct AlbumOverlayRequest: Identifiable {
    let id = UUID()
    let ref: AlbumRef
    let initialInfo: AlbumDTO?
    let source: AlbumCardSource?
}

/// 记录 2 列相簿网格中每张圆角卡片的实时窗口坐标（非 @Observable，滚动期间零重绘）。
@MainActor
final class SharedAlbumFrames {
    var frames: [String: CGRect] = [:]
}

/// 非 @Observable 滚动偏移与顶部 3 张缓存，避免滚动每一帧触发覆盖层重绘。
@MainActor
final class ScrollOffsetBox {
    var y: CGFloat = 0
}

@MainActor
final class TopAssetsBox {
    var items: [Asset] = []
}

@MainActor
final class CardRectBox {
    var rects: [Int: CGRect] = [:]
}

/// 传递给 `ViewerView` 的相簿上下文（浮空圆角卡片、上传者顶栏、居中缩略图条、Save/移出底栏）。
struct SharedViewerContext {
    let albumID: String
    let members: [AlbumMember]
    let sourceCornerRadius: CGFloat
    let viewerCornerRadius: CGFloat
    let frameForID: @MainActor (String) -> CGRect?
    let onRemoveFromAlbum: @MainActor (String) -> Void
}

/// 内存缓存每个相簿最近 3 张预览图 ID（用于扇形堆叠封面与零等待飞散动画）。
@MainActor @Observable
final class SharedAlbumPreviewCache {
    static let shared = SharedAlbumPreviewCache()
    private var cache: [String: [String]] = [:]
    private var inFlight = Set<String>()

    func ids(for albumID: String, fallback: String?, order: String = "desc") -> [String] {
        let key = "\(albumID)-\(order)"
        if let list = cache[key], !list.isEmpty { return list }
        if let fallback { return [fallback] }
        return []
    }

    func loadIfNeeded(albumID: String, order: String = "desc") async {
        let key = "\(albumID)-\(order)"
        guard cache[key] == nil, !inFlight.contains(key) else { return }
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        if let items = try? await ImmichClient.shared.search(
            filter: ["albumIds": ["any": [albumID]]],
            size: 3,
            order: order
        ) {
            cache[key] = items.map(\.id)
        }
    }

    func invalidate(_ albumID: String? = nil) {
        if let albumID {
            cache.keys.filter { $0.hasPrefix("\(albumID)-") }.forEach { cache[$0] = nil }
        } else {
            cache.removeAll()
        }
    }
}

/// 共享相簿布局常量（供卡片飞散动画与真实 2 列网格共享同一份几何计算）。
enum AlbumGridMetrics {
    static let horizontalPadding: CGFloat = 16
    static let columnSpacing: CGFloat = 10
    static let rowSpacing: CGFloat = 10
    static let tileAspect: CGFloat = 0.82
    static let tileCornerRadius: CGFloat = 20
    static let cardThumbCornerRadius: CGFloat = 16
    static let viewerCornerRadius: CGFloat = 28

    /// 在屏幕坐标系内计算 2 列网格第 0/1/2 张卡片的目标位置（顶部安全区 + 导航栏 + 大标题）。
    static func slotRect(index: Int, screenSize: CGSize, safeTop: CGFloat) -> CGRect {
        let tileW = max(1, (screenSize.width - horizontalPadding * 2 - columnSpacing) / 2)
        let tileH = tileW / tileAspect
        let headerAndTitleHeight: CGFloat = safeTop + 149
        let col = index % 2
        let row = index / 2
        let x = horizontalPadding + CGFloat(col) * (tileW + columnSpacing)
        let y = headerAndTitleHeight + CGFloat(row) * (tileH + rowSpacing)
        return CGRect(x: x, y: y, width: tileW, height: tileH)
    }

    /// 计算查看器内浮空圆角卡片的居中尺寸与位置（保持比例、四周纯黑留边）。
    static func viewerCardRect(ratio: Double, screenSize: CGSize, safeTop: CGFloat, safeBottom: CGFloat) -> CGRect {
        let topZone = safeTop + 58
        let bottomZone = safeBottom + 124
        let availW = max(120, screenSize.width - 24)
        let availH = max(160, screenSize.height - topZone - bottomZone)
        let r = max(0.35, min(2.4, ratio))
        let size: CGSize
        if availW / availH > r {
            size = CGSize(width: availH * r, height: availH)
        } else {
            size = CGSize(width: availW, height: availW / r)
        }
        let midY = topZone + availH / 2
        return CGRect(x: (screenSize.width - size.width) / 2,
                      y: midY - size.height / 2,
                      width: size.width,
                      height: size.height)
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

/// Potluck 风格扇形堆叠相簿卡片（适用于所有相簿：我们、我们家、小荔枝……）。
struct SharedAlbumCard: View {
    let album: AlbumDTO
    var fullWidth: Bool = true
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @State private var previews: [String] = []
    @State private var rectBox = CardRectBox()

    private var order: String { album.order ?? "desc" }
    private var cardBg: Color {
        scheme == .dark ? Color(white: 0.14) : Color(white: 0.965)
    }
    private var members: [AlbumMember] {
        if !album.memberList.isEmpty { return album.memberList }
        if !app.userID.isEmpty {
            return [AlbumMember(id: app.userID, name: app.userName, role: "owner")]
        }
        return []
    }
    private var isFlyingThis: Bool { app.flyingAlbumID == album.id }

    /// slot 0 (左 -11°) → 网格左上, slot 1 (右 +11°) → 网格右上, slot 2 (中 0°) → 网格第二行左
    private static let layoutSlots: [(dx: CGFloat, dy: CGFloat, angle: Double, z: Double)] = [
        (-48, 6, -11, 1),
        (48, 6, 11, 2),
        (0, -4, 0, 3),
    ]

    var body: some View {
        let rawIDs = previews.isEmpty
            ? SharedAlbumPreviewCache.shared.ids(for: album.id, fallback: album.albumThumbnailAssetId, order: order)
            : previews
        let displayIDs = mappedIDs(rawIDs)

        VStack(spacing: 12) {
            fannedThumbs(displayIDs, sourceCount: rawIDs.count)
                .frame(height: fullWidth ? 112 : 94)
                .padding(.top, fullWidth ? 8 : 4)

            VStack(spacing: 3) {
                Text(album.albumName)
                    .font(.system(size: fullWidth ? 21 : 17, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(album.assetCount == 1 ? String(localized: "1 个项目") : String(localized: "\(album.assetCount) 个项目"))
                    .font(.system(size: fullWidth ? 14 : 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if !members.isEmpty {
                MemberAvatarStack(members: members, size: fullWidth ? 26 : 22, borderColor: cardBg)
            }
        }
        .padding(.horizontal, fullWidth ? 20 : 14)
        .padding(.vertical, fullWidth ? 18 : 14)
        .frame(maxWidth: fullWidth ? .infinity : nil)
        .background(
            RoundedRectangle(cornerRadius: fullWidth ? 28 : 24, style: .continuous)
                .fill(cardBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: fullWidth ? 28 : 24, style: .continuous)
                .stroke(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.24 : 0.05), radius: 10, x: 0, y: 4)
        .contentShape(RoundedRectangle(cornerRadius: fullWidth ? 28 : 24, style: .continuous))
        .onChange(of: previews) { _, _ in
            let ids = mappedIDs(previews.isEmpty
                ? SharedAlbumPreviewCache.shared.ids(for: album.id, fallback: album.albumThumbnailAssetId, order: order)
                : previews)
            publishSource(displayIDs: ids, rects: rectBox.rects)
        }
        .task(id: "\(album.id)-\(order)") {
            await SharedAlbumPreviewCache.shared.loadIfNeeded(albumID: album.id, order: order)
            previews = SharedAlbumPreviewCache.shared.ids(for: album.id, fallback: album.albumThumbnailAssetId, order: order)
        }
    }

    private func mappedIDs(_ ids: [String]) -> [String] {
        guard !ids.isEmpty else { return [] }
        if ids.count >= 3 { return [ids[0], ids[1], ids[2]] }
        if ids.count == 2 { return [ids[0], ids[1], ids[0]] }
        return [ids[0], ids[0], ids[0]]
    }

    private func publishSource(displayIDs: [String], rects: [Int: CGRect]) {
        guard !displayIDs.isEmpty else { return }
        var slots: [AlbumCardSlot] = []
        for i in 0..<min(3, displayIDs.count) {
            guard let r = rects[i], r.width > 1 else { continue }
            let s = Self.layoutSlots[i]
            slots.append(AlbumCardSlot(assetID: displayIDs[i], rect: r, angle: s.angle, zIndex: s.z))
        }
        if !slots.isEmpty {
            app.albumCardSources[album.id] = AlbumCardSource(albumID: album.id, slots: slots)
        }
    }

    private func fannedThumbs(_ orderedIDs: [String], sourceCount: Int) -> some View {
        let thumbW: CGFloat = fullWidth ? 82 : 66
        let thumbH: CGFloat = fullWidth ? 100 : 80
        let spread: CGFloat = fullWidth ? 1 : 0.78
        return ZStack {
            if orderedIDs.isEmpty {
                RoundedRectangle(cornerRadius: AlbumGridMetrics.cardThumbCornerRadius, style: .continuous)
                    .fill(Color.appFill)
                    .frame(width: thumbW, height: thumbH)
                    .overlay {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: fullWidth ? 28 : 22))
                            .foregroundStyle(.secondary)
                    }
            } else {
                ForEach(0..<min(3, orderedIDs.count), id: \.self) { i in
                    let s = Self.layoutSlots[i]
                    let isGhost = sourceCount == 1 && i > 0
                    AssetThumb(id: orderedIDs[i], size: .thumbnail)
                        .frame(width: thumbW, height: thumbH)
                        .clipShape(RoundedRectangle(cornerRadius: AlbumGridMetrics.cardThumbCornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AlbumGridMetrics.cardThumbCornerRadius, style: .continuous)
                                .stroke(Color.white.opacity(0.92), lineWidth: 1.5)
                        )
                        .shadow(color: .black.opacity(0.16), radius: 8, x: 0, y: 4)
                        .opacity(isFlyingThis ? 0 : (isGhost ? 0.55 : 1))
                        // 先测量未旋转 rect，再施加旋转，确保飞行动画精确无形变偏移
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .global)
                        } action: { rect in
                            if rect.width > 1, !isFlyingThis {
                                rectBox.rects[i] = rect
                                publishSource(displayIDs: orderedIDs, rects: rectBox.rects)
                            }
                        }
                        .rotationEffect(.degrees(s.angle))
                        .offset(x: s.dx * spread, y: s.dy * spread)
                        .zIndex(s.z)
                }
            }
        }
    }
}

/// RootView 级全屏相簿覆盖层：负责「扇形 3 图飞散 → 双列网格」及反向「双列网格 → 扇形 3 图收拢」动画。
private struct OverlayMetrics: Equatable {
    let size: CGSize
    let safeTop: CGFloat
}

struct AlbumDetailOverlay: View {
    let request: AlbumOverlayRequest
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var screenSize: CGSize = .zero
    @State private var safeTop: CGFloat = 59
    @State private var bgOpacity: Double = 0
    @State private var contentOpacity: Double = 0
    @State private var contentOffsetY: CGFloat = 20
    @State private var flightProgress: CGFloat = 0   // 0 = 扇形卡片位置，1 = 2 列网格位置
    @State private var isFlying = false
    @State private var closing = false
    @State private var liveHiddenTopCount = 0        // 飞行中隐藏网格前 3 张避免重影
    @State private var heroSlots: [(slot: AlbumCardSlot, image: UIImage?, targetRect: CGRect)] = []
    @State private var gridFrames = SharedAlbumFrames()
    @State private var scrollBox = ScrollOffsetBox()
    @State private var topAssetsBox = TopAssetsBox()
    @State private var swipeProgress: CGFloat = 0

    var body: some View {
        ZStack {
            // 背景层：展开时淡入纯色底，收拢时透明露出下方相簿列表
            Color.appBackground
                .opacity(bgOpacity * Double(max(0, 1 - swipeProgress * 0.6)))
                .ignoresSafeArea()
                .onGeometryChange(for: OverlayMetrics.self) { g in
                    let sz = CGSize(
                        width: g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing,
                        height: g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom
                    )
                    return OverlayMetrics(size: sz, safeTop: g.safeAreaInsets.top)
                } action: { m in
                    let first = screenSize == .zero
                    screenSize = m.size
                    safeTop = m.safeTop
                    if first { beginOpen() }
                }

            // 真实相簿 2 列网格
            SharedAlbumView(
                ref: request.ref,
                initialInfo: request.initialInfo,
                externalFrames: gridFrames,
                hiddenTopCount: liveHiddenTopCount,
                headerOpacity: contentOpacity,
                onScrollOffsetChange: { scrollBox.y = $0 },
                onTopAssetsChange: { topAssetsBox.items = $0 },
                onClose: { beginClose() }
            )
            .opacity(contentOpacity)
            .offset(y: contentOffsetY)
            .offset(x: swipeProgress * 56)

            // 飞行中的 3 张扇形/网格英雄卡片（固定目标尺寸 + 纯 GPU scaleEffect/offset/rotationEffect）
            if isFlying {
                ForEach(Array(heroSlots.enumerated()), id: \.offset) { _, item in
                    let t = flightProgress
                    let start = item.slot.rect
                    let end = item.targetRect
                    let startScale = max(0.2, start.width / max(1, end.width))
                    let scale = startScale + (1 - startScale) * t
                    let dx = (start.midX - end.midX) * (1 - t)
                    let dy = (start.midY - end.midY) * (1 - t)
                    let angle = item.slot.angle * Double(1 - t)
                    let borderOpacity = Double(max(0, 1 - t * 1.4))

                    Group {
                        if let img = item.image {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                        } else {
                            AssetThumb(id: item.slot.assetID, size: .thumbnail)
                        }
                    }
                    .frame(width: max(1, end.width), height: max(1, end.height))
                    .clipShape(RoundedRectangle(cornerRadius: AlbumGridMetrics.tileCornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AlbumGridMetrics.tileCornerRadius, style: .continuous)
                            .stroke(Color.white.opacity(0.92 * borderOpacity), lineWidth: 2)
                    )
                    .rotationEffect(.degrees(angle))
                    .scaleEffect(scale)
                    .position(x: end.midX, y: end.midY)
                    .offset(x: dx, y: dy)
                    .zIndex(item.slot.zIndex + 10)
                    .allowsHitTesting(false)
                }
                .ignoresSafeArea()
            }
        }
        // 左缘右滑返回手势（触发同款 3 图收拢动画）
        .simultaneousGesture(
            DragGesture(minimumDistance: 16, coordinateSpace: .global)
                .onChanged { value in
                    guard !closing, app.viewer == nil,
                          value.startLocation.x < 30,
                          value.translation.width > 0,
                          abs(value.translation.height) < value.translation.width else { return }
                    swipeProgress = min(1, value.translation.width / 220)
                }
                .onEnded { value in
                    guard swipeProgress > 0 else { return }
                    if value.translation.width > 80 || value.predictedEndTranslation.width > 180 {
                        withAnimation(.easeOut(duration: 0.12)) { swipeProgress = 0 }
                        beginClose()
                    } else {
                        withAnimation(.spring(duration: 0.28, bounce: 0)) { swipeProgress = 0 }
                    }
                }
        )
    }

    private func beginOpen() {
        let source = request.source ?? app.albumCardSources[request.ref.id]
        guard !reduceMotion, let source, !source.slots.isEmpty, screenSize.width > 0 else {
            bgOpacity = 1
            contentOpacity = 1
            contentOffsetY = 0
            liveHiddenTopCount = 0
            return
        }

        // 准备 3 张英雄飞行图（优先直接读取内存缓存零闪烁）
        heroSlots = source.slots.enumerated().map { idx, slot in
            let cached = ImageCache.shared.get("\(slot.assetID)-preview")
                ?? ImageCache.shared.get("\(slot.assetID)-thumbnail")
            let target = AlbumGridMetrics.slotRect(index: idx, screenSize: screenSize, safeTop: safeTop)
            return (slot, cached, target)
        }
        liveHiddenTopCount = heroSlots.count
        flightProgress = 0
        isFlying = true
        app.flyingAlbumID = request.ref.id

        withAnimation(.easeOut(duration: 0.24)) {
            bgOpacity = 1
        }
        withAnimation(.spring(duration: 0.44, bounce: 0.12)) {
            flightProgress = 1
        } completion: {
            liveHiddenTopCount = 0
            isFlying = false
            heroSlots = []
            if !closing { app.flyingAlbumID = nil }
        }
        withAnimation(.easeOut(duration: 0.26).delay(0.06)) {
            contentOpacity = 1
            contentOffsetY = 0
        }
    }

    private func beginClose() {
        guard !closing else { return }
        closing = true
        app.viewer = nil

        let source = app.albumCardSources[request.ref.id] ?? request.source
        let canFlyBack = !reduceMotion && scrollBox.y < 180 && source != nil && !(source?.slots.isEmpty ?? true)

        guard canFlyBack, let source else {
            withAnimation(.easeOut(duration: 0.20)) {
                bgOpacity = 0
                contentOpacity = 0
            } completion: {
                finishClose()
            }
            return
        }

        // 优先使用真实测量到的网格坐标，若尚未加载则用共享几何公式兜底
        heroSlots = source.slots.enumerated().map { idx, slot in
            let assetID = topAssetsBox.items.indices.contains(idx) ? topAssetsBox.items[idx].id : slot.assetID
            let cached = ImageCache.shared.get("\(assetID)-preview")
                ?? ImageCache.shared.get("\(assetID)-thumbnail")
            let currentRect = gridFrames.frames[assetID]
                ?? AlbumGridMetrics.slotRect(index: idx, screenSize: screenSize, safeTop: safeTop)
            let updatedSlot = AlbumCardSlot(assetID: assetID, rect: slot.rect, angle: slot.angle, zIndex: slot.zIndex)
            return (updatedSlot, cached, currentRect)
        }
        liveHiddenTopCount = heroSlots.count
        flightProgress = 1
        isFlying = true
        app.flyingAlbumID = request.ref.id

        withAnimation(.easeOut(duration: 0.14)) {
            contentOpacity = 0
            contentOffsetY = 16
        }
        withAnimation(.easeOut(duration: 0.28).delay(0.04)) {
            bgOpacity = 0
        }
        withAnimation(.spring(duration: 0.38, bounce: 0.06)) {
            flightProgress = 0
        } completion: {
            finishClose()
        }
    }

    private func finishClose() {
        isFlying = false
        heroSlots = []
        liveHiddenTopCount = 0
        app.flyingAlbumID = nil
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { app.albumOverlay = nil }
    }
}

/// Potluck 风格 2 列圆角相簿详情页（适用于全部相簿，带右下角珊瑚粉 `+` 按钮与动态卡片坐标追踪）。
struct SharedAlbumView: View {
    let ref: AlbumRef
    let initialInfo: AlbumDTO?
    var externalFrames: SharedAlbumFrames? = nil
    var hiddenTopCount: Int = 0
    var headerOpacity: Double = 1
    var onScrollOffsetChange: ((CGFloat) -> Void)? = nil
    var onTopAssetsChange: (([Asset]) -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var info: AlbumDTO?
    @State private var assets: [Asset]?
    @State private var sortedAssets: [Asset] = []
    @State private var loadingRest = false
    @State private var loadGeneration = 0
    @State private var localFrames = SharedAlbumFrames()
    @State private var gridID = UUID().uuidString
    @State private var picker = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var showMap = false
    @State private var markers: [MapMarkerDTO] = []

    private var frames: SharedAlbumFrames { externalFrames ?? localFrames }
    private var name: String { info?.albumName ?? initialInfo?.albumName ?? ref.name }
    private var members: [AlbumMember] {
        let m = (info ?? initialInfo)?.memberList ?? []
        if !m.isEmpty { return m }
        if !app.userID.isEmpty { return [AlbumMember(id: app.userID, name: app.userName, role: "owner")] }
        return []
    }
    private var ascending: Bool { ((info ?? initialInfo)?.order ?? "desc") == "asc" }
    private func rebuildSorted() {
        let asc = ascending
        sortedAssets = (assets ?? []).sorted { asc ? $0.date < $1.date : $0.date > $1.date }
        onTopAssetsChange?(Array(sortedAssets.prefix(3)))
    }
    private var countText: String {
        let n = (loadingRest ? (info ?? initialInfo)?.assetCount : nil) ?? assets?.count ?? 0
        return n == 1 ? String(localized: "1 个项目") : String(localized: "\(n) 个项目")
    }

    var body: some View {
        let list = sortedAssets
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                // 不画背景色，由 AlbumDetailOverlay 统一控制淡入/淡出透明度
                if onClose == nil { Color.appBackground.ignoresSafeArea() }

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        // 顶部留出固定导航栏高度
                        Color.clear
                            .frame(height: 52)
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                -proxy.frame(in: .named("albumScroll")).minY
                            } action: { offset in
                                onScrollOffsetChange?(max(0, offset))
                            }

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
                                Label(name, systemImage: "photo.on.rectangle.angled")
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
                                    GridItem(.flexible(), spacing: AlbumGridMetrics.columnSpacing),
                                    GridItem(.flexible(), spacing: AlbumGridMetrics.columnSpacing)
                                ],
                                spacing: AlbumGridMetrics.rowSpacing
                            ) {
                                ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                                    Button {
                                        openViewer(list, at: i)
                                    } label: {
                                        sharedTile(a, index: i)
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
                                                withAnimation(.snappy) {
                                                    assets?.removeAll { $0.id == a.id }
                                                    sortedAssets.removeAll { $0.id == a.id }
                                                }
                                                onTopAssetsChange?(Array(sortedAssets.prefix(3)))
                                                SharedAlbumPreviewCache.shared.invalidate(ref.id)
                                                app.toast(String(localized: "Aus Album entfernt"))
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, AlbumGridMetrics.horizontalPadding)
                        }
                    }
                    .padding(.bottom, 110)
                }
                .coordinateSpace(name: "albumScroll")
                .scrollIndicators(.hidden)

                // 顶部导航栏
                VStack {
                    topBar(list)
                        .padding(.bottom, 12)
                        .background(alignment: .top) {
                            LinearGradient(
                                colors: [
                                    Color.appBackground.opacity(headerOpacity),
                                    Color.appBackground.opacity(0.88 * headerOpacity),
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

                // 右下角珊瑚粉 `+` 添加照片悬浮按钮（覆盖层模式无需给 BottomBar 让位，贴近底部更像 Potluck）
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
                .padding(.bottom, onClose != nil ? 28 : 96)
                .accessibilityLabel(String(localized: "Fotos hinzufügen"))
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showMap) { MapScreen(markers: markers) }
        }
        .task { await load() }
        .onChange(of: info?.order) { _, _ in rebuildSorted() }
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
                        if let onClose { onClose() } else { dismiss() }
                    } catch {
                        app.toast(String(localized: "Hat nicht geklappt"))
                    }
                }
            }
        } message: {
            Text(String(localized: "Die Fotos und Videos bleiben in deiner Mediathek."))
        }
    }

    private func sharedTile(_ a: Asset, index: Int) -> some View {
        let hideForHero = index < hiddenTopCount
        let hideForViewer = app.viewer != nil && app.zoomID == a.id && app.zoomOwner == gridID
        return Color.appFill
            .aspectRatio(AlbumGridMetrics.tileAspect, contentMode: .fit)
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
            .clipShape(RoundedRectangle(cornerRadius: AlbumGridMetrics.tileCornerRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: AlbumGridMetrics.tileCornerRadius, style: .continuous))
            .opacity((hideForHero || hideForViewer) ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { rect in
                frames.frames[a.id] = rect
            }
    }

    private func topBar(_ list: [Asset]) -> some View {
        HStack(spacing: 10) {
            Button {
                if let onClose { onClose() } else { dismiss() }
            } label: {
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
            sourceCornerRadius: AlbumGridMetrics.tileCornerRadius,
            viewerCornerRadius: AlbumGridMetrics.viewerCornerRadius,
            frameForID: { id in frames.frames[id] },
            onRemoveFromAlbum: { id in
                withAnimation(.snappy) {
                    assets?.removeAll { $0.id == id }
                    sortedAssets.removeAll { $0.id == id }
                }
                onTopAssetsChange?(Array(sortedAssets.prefix(3)))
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
                if assets == nil || shown { assets = fresh; rebuildSorted(); shown = true }
            }
            if gen == loadGeneration { assets = fresh; rebuildSorted() }
        } catch {
            if gen == loadGeneration, assets == nil { assets = []; sortedAssets = [] }
        }
    }
}

/// Potluck 风格底部圆角缩略图条：第 1 张靠左铺满无空白，滑动后自动居中高亮当前照片。
struct PotluckStrip: View {
    let assets: [Asset]
    @Binding var selection: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(assets) { a in
                        let active = a.id == selection
                        Button {
                            guard selection != a.id else { return }
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(.snappy(duration: 0.22)) { selection = a.id }
                        } label: {
                            AssetThumb(id: a.id, size: .thumbnail)
                                .frame(width: 42, height: 42)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(Color.white, lineWidth: active ? 2 : 0)
                                )
                                .scaleEffect(active ? 1.0 : 0.84)
                                .opacity(active ? 1 : 0.55)
                        }
                        .buttonStyle(.plain)
                        .id(a.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            .frame(height: 50)
            .onChange(of: selection, initial: true) { old, id in
                if old == id {
                    proxy.scrollTo(id, anchor: .center)
                } else {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }
}

struct TilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .animation(.easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

/// 将相簿里的原图/视频保存到 iPhone 系统相册。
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
