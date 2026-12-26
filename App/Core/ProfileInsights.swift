import SwiftUI

// MARK: - Immich 状态统计 DTO

struct ServerStorageDTO: Decodable, Sendable {
    let diskAvailable: String
    let diskSize: String
    let diskUse: String
    let diskAvailableRaw: Int64?
    let diskSizeRaw: Int64?
    let diskUseRaw: Int64?
    let diskUsagePercentage: Double
}

struct ServerStatisticsDTO: Decodable, Sendable {
    let photos: Int
    let videos: Int
    let usage: Int64?
    let usageByUser: [UserUsageDTO]?

    struct UserUsageDTO: Decodable, Sendable {
        let userId: String
        let userName: String?
        let photos: Int
        let videos: Int
    }
}

struct ServerAboutDTO: Decodable, Sendable {
    let version: String
}

struct JobStatusDTO: Decodable, Sendable {
    let queueStatus: QueueStatus
    let jobCounts: JobCounts

    struct QueueStatus: Decodable, Sendable {
        let isPaused: Bool
        let isActive: Bool
    }

    struct JobCounts: Decodable, Sendable {
        let active: Int
        let completed: Int
        let failed: Int
        let delayed: Int
        let waiting: Int
        let paused: Int
    }
}

struct WorkerQueueItem: Identifiable, Sendable {
    let id: String
    let title: String
    let isPaused: Bool
    let isActive: Bool
    let active: Int
    let waiting: Int
    let failed: Int
    let completed: Int

    var pending: Int { active + waiting }
    var hasIssue: Bool { failed > 0 }
}

// MARK: - 热力图数据结构

struct HeatmapDay: Identifiable, Sendable {
    let dayKey: Int
    let date: Date
    let count: Int
    let month: Int
    let column: Int
    let row: Int
    var id: Int { dayKey }
}

struct HeatmapData: Sendable {
    let weeks: Int
    let days: [HeatmapDay]
    let monthLabels: [(column: Int, label: String)]
    let totalPhotos: Int
    let activeDays: Int
    let maxCount: Int

    static let empty = HeatmapData(weeks: 20, days: [], monthLabels: [], totalPhotos: 0, activeDays: 0, maxCount: 0)
}

// MARK: - 数据加载器

@MainActor @Observable
final class ProfileStatsModel {
    var storage: ServerStorageDTO?
    var serverStats: ServerStatisticsDTO?
    var assetStats: (images: Int, videos: Int)?
    var serverVersion: String?
    var workers: [WorkerQueueItem] = []
    var heatmap: HeatmapData = .empty
    var loaded = false

    private static var coreQueues: [(key: String, title: String)] { [
        ("thumbnailGeneration", String(localized: "缩略图")),
        ("metadataExtraction", String(localized: "元数据")),
        ("smartSearch", String(localized: "智能搜索")),
        ("faceDetection", String(localized: "人脸检测")),
        ("ocr", String(localized: "文字 OCR")),
        ("videoConversion", String(localized: "视频转码")),
    ] }

    private static var extraQueueTitles: [String: String] { [
        "facialRecognition": String(localized: "人脸聚类"),
        "duplicateDetection": String(localized: "重复检测"),
        "backgroundTask": String(localized: "后台任务"),
        "storageTemplateMigration": String(localized: "路径迁移"),
        "migration": String(localized: "数据迁移"),
        "search": String(localized: "搜索索引"),
        "sidecar": "Sidecar",
        "library": String(localized: "图库扫描"),
        "notifications": String(localized: "通知推送"),
        "backupDatabase": String(localized: "库备份"),
        "workflow": String(localized: "工作流"),
        "integrityCheck": String(localized: "完整性"),
        "editor": String(localized: "图像编辑"),
    ] }

    func load() async {
        let client = ImmichClient.shared
        async let st = client.serverStorage()
        async let ss = client.serverStatistics()
        async let ast = client.statistics()
        async let ab = client.serverAbout()
        async let jb = client.serverJobs()

        let (storageVal, serverStatsVal, assetStatsVal, aboutVal, jobsVal) = await (st, ss, ast, ab, jb)
        storage = storageVal
        serverStats = serverStatsVal
        assetStats = assetStatsVal
        serverVersion = aboutVal?.version
        workers = Self.formatWorkers(jobsVal)
        loaded = true
    }

    private static func formatWorkers(_ map: [String: JobStatusDTO]?) -> [WorkerQueueItem] {
        guard let map, !map.isEmpty else { return [] }
        var out: [WorkerQueueItem] = []
        var used = Set<String>()
        for (key, title) in coreQueues {
            guard let dto = map[key] else { continue }
            used.insert(key)
            out.append(WorkerQueueItem(
                id: key, title: title,
                isPaused: dto.queueStatus.isPaused, isActive: dto.queueStatus.isActive,
                active: dto.jobCounts.active, waiting: dto.jobCounts.waiting,
                failed: dto.jobCounts.failed, completed: dto.jobCounts.completed
            ))
        }
        for (key, dto) in map.sorted(by: { $0.key < $1.key }) where !used.contains(key) {
            let jc = dto.jobCounts
            if jc.active > 0 || jc.waiting > 0 || jc.failed > 0 || dto.queueStatus.isPaused {
                out.append(WorkerQueueItem(
                    id: key, title: extraQueueTitles[key] ?? key,
                    isPaused: dto.queueStatus.isPaused, isActive: dto.queueStatus.isActive,
                    active: jc.active, waiting: jc.waiting,
                    failed: jc.failed, completed: jc.completed
                ))
            }
        }
        return out
    }

    /// 计算最近 `weeks` 周（默认 20 周 = 140 天）的每日拍摄数量热力图。
    func rebuildHeatmap(from assets: [Asset], weeks: Int = 20) {
        var counts: [Int: Int] = [:]
        counts.reserveCapacity(assets.count / 4)
        for a in assets {
            counts[DateParsing.wallDayKey(a.date), default: 0] += 1
        }
        let localNow = Date().addingTimeInterval(TimeInterval(TimeZone.current.secondsFromGMT()))
        let cal = Calendar.wall
        let todayStart = cal.startOfDay(for: localNow)
        // 周一为每周第一天（weekday: 1=Sun, 2=Mon...7=Sat）
        let weekday = cal.component(.weekday, from: todayStart)
        let offsetFromMonday = (weekday + 5) % 7
        let currentWeekMonday = cal.date(byAdding: .day, value: -offsetFromMonday, to: todayStart) ?? todayStart
        let start = cal.date(byAdding: .day, value: -(weeks - 1) * 7, to: currentWeekMonday) ?? currentWeekMonday

        var days: [HeatmapDay] = []
        days.reserveCapacity(weeks * 7)
        var labels: [(Int, String)] = []
        var lastMonth = -1
        var total = 0
        var active = 0
        var maxCount = 0

        for col in 0..<weeks {
            for row in 0..<7 {
                guard let d = cal.date(byAdding: .day, value: col * 7 + row, to: start) else { continue }
                if d > todayStart { continue }
                let key = DateParsing.wallDayKey(d)
                let c = counts[key] ?? 0
                let m = cal.component(.month, from: d)
                if row == 0 && m != lastMonth {
                    labels.append((col, d.formatted(.dateTime.month(.abbreviated))))
                    lastMonth = m
                }
                if c > 0 { active += 1; total += c; if c > maxCount { maxCount = c } }
                days.append(HeatmapDay(dayKey: key, date: d, count: c, month: m, column: col, row: row))
            }
        }
        heatmap = HeatmapData(weeks: weeks, days: days, monthLabels: labels, totalPhotos: total, activeDays: active, maxCount: maxCount)
    }
}

// MARK: - 拍摄热力图卡片

struct CaptureHeatmapCard: View {
    let data: HeatmapData
    @State private var selected: HeatmapDay?
    @State private var containerWidth: CGFloat = 330

    private static let cellSpacing: CGFloat = 3
    private static let rows = 7

    private var cellWidth: CGFloat {
        let cols = max(1, data.weeks)
        return max(4, (containerWidth - CGFloat(cols - 1) * Self.cellSpacing) / CGFloat(cols))
    }

    private var gridHeight: CGFloat {
        CGFloat(Self.rows) * cellWidth + CGFloat(Self.rows - 1) * Self.cellSpacing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 6) {
                    Image(systemName: "flame")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "拍摄热力图"))
                        .font(.subheadline.weight(.semibold))
                }
                Spacer(minLength: 8)
                if let s = selected {
                    Text(String(localized: "\(s.date.formatted(.dateTime.month(.defaultDigits).day(.defaultDigits))) · \(s.count) 张"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.green.opacity(0.14)))
                        .transition(.opacity)
                } else {
                    Text(String(localized: "近 \(data.weeks) 周 · \(data.activeDays) 天 · \(data.totalPhotos.formatted()) 张"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                // 月份标签
                ZStack(alignment: .leading) {
                    Color.clear.frame(height: 12)
                    ForEach(data.monthLabels, id: \.column) { item in
                        let rawOffset = CGFloat(item.column) * (cellWidth + Self.cellSpacing)
                        Text(item.label)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .offset(x: min(rawOffset, max(0, containerWidth - 36)))
                    }
                }

                // Canvas 渲染全部格子（单次 GPU 绘制，零视图树开销）
                Canvas { ctx, _ in
                    let r = min(3.5, cellWidth * 0.28)
                    for day in data.days {
                        let x = CGFloat(day.column) * (cellWidth + Self.cellSpacing)
                        let y = CGFloat(day.row) * (cellWidth + Self.cellSpacing)
                        let rect = CGRect(x: x, y: y, width: cellWidth, height: cellWidth)
                        let path = RoundedRectangle(cornerRadius: r, style: .continuous).path(in: rect)
                        ctx.fill(path, with: .color(Self.color(for: day.count)))
                        if selected?.dayKey == day.dayKey {
                            ctx.stroke(path, with: .color(.primary.opacity(0.75)), lineWidth: 1.5)
                        }
                    }
                }
                .frame(height: gridHeight)
                .contentShape(Rectangle())
                .onTapGesture { loc in
                    let step = cellWidth + Self.cellSpacing
                    let col = max(0, min(max(0, data.weeks - 1), Int(loc.x / step)))
                    let row = max(0, min(Self.rows - 1, Int(loc.y / step)))
                    if let hit = data.days.first(where: { $0.column == col && $0.row == row }) {
                        withAnimation(.easeOut(duration: 0.16)) {
                            selected = (selected?.dayKey == hit.dayKey) ? nil : hit
                        }
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                if w > 0, abs(w - containerWidth) > 0.5 { containerWidth = w }
            }

            // 底部图例
            HStack(spacing: 4) {
                Spacer()
                Text(String(localized: "少")).font(.system(size: 10)).foregroundStyle(.secondary)
                ForEach([0, 1, 3, 7, 14], id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(Self.color(for: level))
                        .frame(width: 9, height: 9)
                }
                Text(String(localized: "多")).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "拍摄热力图，近 \(data.weeks) 周活跃 \(data.activeDays) 天，共 \(data.totalPhotos) 张"))
        .accessibilityHint(String(localized: "轻点日期格可查看当天拍摄张数"))
    }

    private static func color(for count: Int) -> Color {
        switch count {
        case 0: return Color.primary.opacity(0.065)
        case 1...2: return Color.green.opacity(0.30)
        case 3...5: return Color.green.opacity(0.54)
        case 6...12: return Color.green.opacity(0.76)
        default: return Color.green
        }
    }
}

// MARK: - 服务器资源与后台任务卡片

struct ServerStatusCard: View {
    let storage: ServerStorageDTO?
    let serverStats: ServerStatisticsDTO?
    let workers: [WorkerQueueItem]
    @State private var showFailedAlert = false

    private var activeCount: Int { workers.reduce(0) { $0 + $1.pending } }
    private var failedCount: Int { workers.reduce(0) { $0 + $1.failed } }
    private var failedSummary: String {
        workers.filter { $0.failed > 0 }
            .map { "\($0.title): \($0.failed)" }
            .joined(separator: "\n")
    }
    private var jobsAdminURL: URL? {
        guard let base = ImmichClient.shared.baseURL else { return nil }
        return base.appendingPathComponent("admin/jobs-status")
    }

    private var workerSummaryColor: Color {
        if failedCount > 0 { return .orange }
        if activeCount > 0 { return .blue }
        return .green
    }

    private var workerSummaryText: String {
        if activeCount > 0 { return String(localized: "\(activeCount) 项处理中") }
        if failedCount > 0 { return String(localized: "\(failedCount) 项失败") }
        return String(localized: "全部空闲")
    }

    private func storageTint(_ pct: Double) -> Color {
        if pct >= 90 { return .red }
        if pct >= 75 { return .orange }
        return .blue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let storage {
                let pct = max(0, min(100, storage.diskUsagePercentage))
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        HStack(spacing: 6) {
                            Image(systemName: "internaldrive")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text(String(localized: "存储占用"))
                                .font(.subheadline.weight(.semibold))
                        }
                        Spacer(minLength: 8)
                        Text("\(storage.diskUse) / \(storage.diskSize)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(storageTint(pct).gradient)
                                .frame(width: max(6, geo.size.width * CGFloat(pct / 100.0)))
                        }
                    }
                    .frame(height: 6.5)

                    HStack(spacing: 6) {
                        Text(String(localized: "已用 \(String(format: "%.1f", pct))% · 剩余 \(storage.diskAvailable)"))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        if let ss = serverStats, (ss.usageByUser?.count ?? 0) > 1 {
                            Text(String(localized: "全服 \((ss.photos + ss.videos).formatted()) 项"))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if storage != nil && !workers.isEmpty {
                Divider().opacity(0.6)
            }

            if !workers.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .center) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(workerSummaryColor)
                                .frame(width: 7, height: 7)
                            Text(String(localized: "后台任务"))
                                .font(.subheadline.weight(.semibold))
                        }
                        Spacer()
                        if failedCount > 0 {
                            Button { showFailedAlert = true } label: {
                                HStack(spacing: 3) {
                                    Text(workerSummaryText)
                                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                                }
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(workerSummaryColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(workerSummaryColor.opacity(0.12)))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(workerSummaryText)
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(workerSummaryColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(workerSummaryColor.opacity(0.12)))
                        }
                    }

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        ForEach(workers) { w in
                            WorkerChip(item: w)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 1)
        .alert(String(localized: "服务端失败任务"), isPresented: $showFailedAlert) {
            if let url = jobsAdminURL {
                Button(String(localized: "打开管理页")) { UIApplication.shared.open(url) }
            }
            Button(String(localized: "好"), role: .cancel) {}
        } message: {
            Text(failedSummary)
        }
    }
}

private struct WorkerChip: View {
    let item: WorkerQueueItem

    private var dotColor: Color {
        if item.isPaused { return .secondary }
        if item.failed > 0 { return .orange }
        if item.pending > 0 { return .blue }
        return .green
    }

    private var statusText: String {
        if item.isPaused { return String(localized: "已暂停") }
        if item.pending > 0 { return "\(item.pending)" }
        if item.failed > 0 { return String(localized: "\(item.failed) 失败") }
        return String(localized: "空闲")
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            Text(item.title)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(statusText)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(item.pending > 0 || item.failed > 0 ? dotColor : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            if item.pending > 0 {
                let ratio: CGFloat = item.active > 0 ? 0.6 : 0.25
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Color.blue.opacity(0.15)
                        Color.blue.frame(width: geo.size.width * ratio)
                    }
                }
                .frame(height: 2)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.appFill)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
