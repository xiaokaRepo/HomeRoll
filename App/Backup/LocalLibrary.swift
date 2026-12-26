import os
import UIKit
import Photos

extension Asset {
    /// Liegt (noch) nur auf diesem iPhone – Kennung „local:<PhotoKit-ID>“, wird nach dem Sichern durch das Server-Objekt ersetzt
    var isLocalOnly: Bool { id.hasPrefix(LocalPending.prefix) }
    var localIdentifier: String? { isLocalOnly ? String(id.dropFirst(LocalPending.prefix.count)) : nil }
}

/// Neue Fotos und Bildschirmfotos bemerken, solange die App offen ist (Fotos-Änderungsmeldung) – dann gleich sichern
/// und in der Mediathek zeigen. Die Immich-App macht das nur beim Öffnen; ein Beobachter weckt keine eingefrorene App.
final class LibraryWatcher: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    static let shared = LibraryWatcher()
    private var registered = false
    private var pending: Task<Void, Never>?

    /// Nur mit Fotozugriff anmelden – sonst würde iOS hier nach der Freigabe fragen
    @MainActor func start() {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard !registered, s == .authorized || s == .limited else { return }
        registered = true
        PHPhotoLibrary.shared().register(self)
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in
            // mehrere Meldungen kurz hintereinander (Serienbild, Live Photo) zusammenfassen
            pending?.cancel()
            pending = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
                LocalPending.shared.refresh()
                BackupEngine.shared.libraryChanged()
            }
        }
    }
}

/// Fotos der letzten Wochen, die noch nicht auf dem Server sind – erscheinen wie in der Immich-App sofort in der
/// Mediathek (Bild direkt vom iPhone) mit durchgestrichener Wolke bzw. Fortschrittsring beim Hochladen.
@MainActor @Observable
final class LocalPending {
    static let shared = LocalPending()
    nonisolated static let prefix = "local:"
    enum Badge: Equatable { case waiting, uploading(Double), processing }
    private enum RemoteStatus { case activeTimeline, hiddenOrTrashed }

    @ObservationIgnored weak var timeline: TimelineStore?
    /// Zustand je Kachel-Kennung
    private(set) var badges: [String: Badge] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reconcileTask: Task<Void, Never>?
    /// 已向服务器核对过的 remote ID 状态，防止回收站/归档/已删资产永远卡在 `.processing` 并无限轮询
    @ObservationIgnored private var remoteStatus: [String: RemoteStatus] = [:]
    @ObservationIgnored private var reloadAttempts = 0
    @ObservationIgnored private var lastAccount = ""
    /// Nur neuere Fotos zeigen: ältere liegen nach einem eigenen Import oft schon auf dem Server, ohne dass dieses
    /// iPhone sie kennt (keine Prüfsumme ohne Hochladen) – sonst stünden Tausende doppelt in der Mediathek.
    private let window: TimeInterval = 30 * 86400

    func resetRemoteCache() {
        remoteStatus.removeAll()
        reloadAttempts = 0
    }

    func refresh() {
        task?.cancel()
        task = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let (items, toReconcile) = collect()
            apply(items)
            if !toReconcile.isEmpty { reconcile(toReconcile) }
        }
    }

    private func collect() -> ([(Asset, Badge)], [String]) {
        let engine = BackupEngine.shared
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard engine.enabled, !engine.needsConsent, s == .authorized || s == .limited, let timeline,
              !timeline.account.isEmpty else { return ([], []) }
        if timeline.account != lastAccount {
            lastAccount = timeline.account
            resetRemoteCache()
        }
        engine.useAccount(timeline.account)
        var since = Date().addingTimeInterval(-window)
        if !engine.fullLibrary, let c = engine.importCutoff, c > since { since = c }
        let o = PHFetchOptions()
        o.predicate = NSPredicate(format: "creationDate >= %@ AND (mediaType == %d OR mediaType == %d)", since as NSDate,
                                  PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        var out: [(Asset, Badge)] = []
        var toReconcile: [String] = []
        var seenReconcile = Set<String>()
        PHAsset.fetchAssets(with: o).enumerateObjects { a, _, _ in
            let lid = a.localIdentifier
            let remote = engine.remoteID(forLocal: lid)
            let edited = engine.editedID(forLocal: lid)
            // schon gesichert und in der Zeitleiste → das Server-Objekt zeigt es. Bei Bearbeiteten zeigt die Zeitleiste
            // nur die Fassung oben auf dem Stapel, das Original selbst nie → auch nach der bearbeiteten Fassung schauen.
            if let remote, timeline.asset(remote) != nil { return }
            if let edited, timeline.asset(edited) != nil { return }
            // 若已在服务器上确认移入回收站/归档/锁定/彻底删除，则不再以“正在处理”占位显示
            if let remote, self.remoteStatus[remote] == .hiddenOrTrashed { return }
            if let edited, self.remoteStatus[edited] == .hiddenOrTrashed { return }
            if engine.uploading[lid] == nil, let checkID = edited ?? remote, self.remoteStatus[checkID] == nil,
               seenReconcile.insert(checkID).inserted {
                toReconcile.append(checkID)
            }
            let badge: Badge = engine.uploading[lid].map { .uploading($0) } ?? (remote != nil ? .processing : .waiting)
            let created = a.creationDate ?? Date()
            let wall = created.addingTimeInterval(TimeInterval(TimeZone.current.secondsFromGMT(for: created)))
            let ratio = a.pixelHeight > 0 ? Double(a.pixelWidth) / Double(a.pixelHeight) : 1
            out.append((Asset(id: Self.prefix + lid, isImage: a.mediaType == .image, isFavorite: a.isFavorite, date: wall, ratio: ratio,
                              durationMs: a.mediaType == .video ? Int(a.duration * 1000) : nil, livePhotoVideoId: nil,
                              city: nil, country: nil), badge))
        }
        return (out, toReconcile)
    }

    private func reconcile(_ ids: [String]) {
        guard reconcileTask == nil, !Connectivity.shared.serverOffline else { return }
        let batch = Array(ids.prefix(40))
        reconcileTask = Task { @MainActor [weak self] in
            defer { self?.reconcileTask = nil }
            var changed = false
            for id in batch {
                if Task.isCancelled { return }
                do {
                    let dto = try await ImmichClient.shared.asset(id)
                    let hiddenOrTrashed = (dto.isTrashed == true) || ((dto.visibility ?? "timeline") != "timeline")
                    let st: RemoteStatus = hiddenOrTrashed ? .hiddenOrTrashed : .activeTimeline
                    if self?.remoteStatus[id] != st {
                        self?.remoteStatus[id] = st
                        if st == .hiddenOrTrashed { changed = true }
                    }
                } catch APIError.http(let code, _) where code == 404 {
                    self?.remoteStatus[id] = .hiddenOrTrashed
                    changed = true
                } catch {
                    // 网络波动/超时：下次再试
                }
            }
            if changed { self?.refresh() }
        }
    }

    private func apply(_ items: [(Asset, Badge)]) {
        let b = Dictionary(items.map { ($0.0.id, $0.1) }, uniquingKeysWith: { a, _ in a })
        if b != badges { badges = b; NotificationCenter.default.post(name: .localBadgesChanged, object: nil) }
        timeline?.setLocal(items.map(\.0))
        // Hochgeladen, aber noch nicht in der Zeitleiste → begrenzt nachladen (最多 3 次，杜绝无限轮询)
        let hasActiveProcessing = items.contains { pair in
            guard pair.1 == .processing, let lid = pair.0.localIdentifier,
                  let r = BackupEngine.shared.remoteID(forLocal: lid) else { return false }
            return remoteStatus[r] != .hiddenOrTrashed
        }
        if hasActiveProcessing {
            reloadSoon()
        } else {
            reloadAttempts = 0
        }
    }

    /// Nach einem Upload: der Server braucht ein paar Sekunden (Vorschau, Metadaten) → dann neueste Monate nachladen.
    func reloadSoon() {
        guard reloadTask == nil, reloadAttempts < 3 else { return }
        reloadAttempts += 1
        reloadTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            reloadTask = nil
            await timeline?.reload()
            refresh()
        }
    }

    /// 从 iPhone 相册删除仅本地/未同步完成的照片，并同步清理本地备份记录。
    func deleteLocal(_ a: Asset, app: AppModel, onDone: (() -> Void)? = nil) {
        guard let lid = a.localIdentifier,
              let ph = PHAsset.fetchAssets(withLocalIdentifiers: [lid], options: nil).firstObject else {
            if let lid = a.localIdentifier { BackupEngine.shared.forget([lid]) }
            refresh()
            onDone?()
            return
        }
        Task { @MainActor in
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.deleteAssets([ph] as NSArray)
                }
                BackupEngine.shared.forget([lid])
                refresh()
                app.toast(String(localized: "已从 iPhone 删除"))
                onDone?()
            } catch {
                app.toast(String(localized: "无法从 iPhone 删除"))
            }
        }
    }

    /// 清除该照片的本地备份记录并立即重新加入上传队列。
    func reupload(_ a: Asset, app: AppModel) {
        guard let lid = a.localIdentifier else { return }
        if let r = BackupEngine.shared.remoteID(forLocal: lid) { remoteStatus[r] = nil }
        if let e = BackupEngine.shared.editedID(forLocal: lid) { remoteStatus[e] = nil }
        BackupEngine.shared.forget([lid])
        reloadAttempts = 0
        refresh()
        app.toast(String(localized: "已加入重新上传队列"))
        BackupEngine.shared.start()
    }

    /// Fortschritt während des Hochladens nur am Ring ändern, ohne die Mediathek neu zu bündeln
    func progressChanged(_ lid: String) {
        guard let p = BackupEngine.shared.uploading[lid] else { return }
        let id = Self.prefix + lid
        if badges[id] != nil {
            badges[id] = .uploading(p)
            NotificationCenter.default.post(name: .localBadgesChanged, object: nil)
        }
    }

    /// Vorschau direkt aus der Fotos-Mediathek
    nonisolated static func image(_ lid: String, _ size: ImmichClient.Size) async -> UIImage? {
        guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [lid], options: nil).firstObject else { return nil }
        let px: CGSize = switch size {
        case .thumbnail: CGSize(width: 360, height: 360)
        case .preview: CGSize(width: 1440, height: 1440)
        default: PHImageManagerMaximumSize
        }
        let o = PHImageRequestOptions()
        o.deliveryMode = .highQualityFormat
        o.isNetworkAccessAllowed = true
        o.resizeMode = .fast
        return await withCheckedContinuation { c in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            PHImageManager.default().requestImage(for: a, targetSize: px, contentMode: .aspectFill, options: o) { img, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                let failed = info?[PHImageErrorKey] != nil
                if degraded && !cancelled && !failed { return }
                let shouldResume = resumed.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if shouldResume { c.resume(returning: img) }
            }
        }
    }
}

extension Notification.Name { static let localBadgesChanged = Notification.Name("localBadgesChanged") }
