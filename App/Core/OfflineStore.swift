import Foundation
import Network
import UIKit

/// Vorschaubilder dauerhaft auf dem iPhone – damit die Mediathek auch ohne Verbindung zum Server
/// durchblätterbar ist (wie „Speicher optimieren“ bei Apple: Vorschau da, Original nur mit Netz).
/// Liegt in Application Support (iOS räumt es nicht weg) und ist vom iPhone-Backup ausgenommen.
/// Datei je Objekt: `<id>_<thumbhash-Anfang>` – ändert der Server die Vorschau (Bearbeitung), passt der Name nicht mehr.
final class OfflineStore: @unchecked Sendable {
    static let shared = OfflineStore()
    enum Kind: String, CaseIterable { case thumbnail, preview }

    private struct PackEntry {
        var name: String
        var offset: UInt64
        var length: UInt32
    }

    private let root: URL
    private let lock = NSLock()
    private var keys: [Kind: [String: String]] = [:]     // id → Dateiname (legacy + preview)
    private var sizes: [Kind: Int] = [:]
    /// Append-only thumbnail packfile (`thumbs.pack`) + compact binary index (`thumbs.idx`).
    private var packEntries: [String: PackEntry] = [:]
    private var packSize: UInt64 = 0
    private var packDeadBytes: UInt64 = 0
    private var packReadFD: Int32 = -1
    private var packWriteHandle: FileHandle?
    private let packWriteQueue = DispatchQueue(label: "offline.pack.write", qos: .utility)
    private var packIdxDirty = false
    /// In-memory LRU access timestamps for `.preview` (Unix seconds) — replaces synchronous `setAttributes` on read!
    private var previewAccess: [String: UInt32] = [:]
    private var previewAccessDirty = false
    private var flushTimer: DispatchSourceTimer?
    private(set) var ready = false

    private var packURL: URL { root.appendingPathComponent("thumbs.pack") }
    private var packIdxURL: URL { root.appendingPathComponent("thumbs.idx") }
    private var previewLRUURL: URL { root.appendingPathComponent("preview-lru.bin") }

    init() {
        root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("offline")
        for k in Kind.allCases { try? FileManager.default.createDirectory(at: root.appendingPathComponent(k.rawValue), withIntermediateDirectories: true) }
        var r = root; var v = URLResourceValues(); v.isExcludedFromBackup = true; try? r.setResourceValues(v)
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.flushMetadata()
        }
        Task.detached(priority: .utility) { self.scan() }
    }

    /// Bestand einlesen: `thumbs.idx` sofort (O(1) Datei), Legacy-`thumbnail/` + `preview/` im Hintergrund.
    private func scan() {
        var pe: [String: PackEntry] = [:]
        var pSize: UInt64 = 0
        var pLive: UInt64 = 0
        if FileManager.default.fileExists(atPath: packURL.path) {
            pSize = (try? packURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { UInt64($0) } ?? 0
            if let idxData = try? Data(contentsOf: packIdxURL), let loaded = Self.decodePackIndex(idxData) {
                for (id, e) in loaded where e.offset &+ UInt64(e.length) <= pSize {
                    pe[id] = e
                    pLive &+= UInt64(e.length)
                }
            }
        }
        var lru: [String: UInt32] = [:]
        if let d = try? Data(contentsOf: previewLRUURL), let loaded = try? JSONDecoder().decode([String: UInt32].self, from: d) {
            lru = loaded
        }

        var k: [Kind: [String: String]] = [:], s: [Kind: Int] = [:]
        for kind in Kind.allCases {
            var map: [String: String] = [:], total = 0
            let dir = root.appendingPathComponent(kind.rawValue)
            if let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let u as URL in e where !u.hasDirectoryPath {
                    let name = u.lastPathComponent
                    guard let us = name.firstIndex(of: "_") else { continue }
                    let id = String(name[..<us])
                    // Don't double-count legacy thumbnail if already present in packfile
                    if kind == .thumbnail, pe[id] != nil { continue }
                    map[id] = name
                    total += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                }
            }
            k[kind] = map; s[kind] = total
        }

        let rfd = open(packURL.path, O_RDONLY | O_CREAT, 0o644)
        let wh = FileHandle(forWritingAtPath: packURL.path)
        _ = try? wh?.seekToEnd()

        lock.lock()
        packEntries = pe
        packSize = pSize
        packDeadBytes = pSize > pLive ? pSize - pLive : 0
        packReadFD = rfd
        packWriteHandle = wh
        previewAccess = lru
        keys = k
        sizes = s
        ready = true
        lock.unlock()
        Task { @MainActor in OfflineSync.shared.kick() }
    }

    private func scheduleFlush() {
        lock.lock()
        if flushTimer != nil { lock.unlock(); return }
        let timer = DispatchSource.makeTimerSource(queue: packWriteQueue)
        timer.schedule(deadline: .now() + 3.0)
        timer.setEventHandler { [weak self] in
            self?.lock.lock(); self?.flushTimer?.cancel(); self?.flushTimer = nil; self?.lock.unlock()
            self?.flushMetadata()
        }
        flushTimer = timer
        lock.unlock()
        timer.resume()
    }

    private func flushMetadata() {
        let (idxSnap, lruSnap): ([String: PackEntry]?, [String: UInt32]?) = lock.withLock {
            let i = packIdxDirty ? packEntries : nil
            let l = previewAccessDirty ? previewAccess : nil
            packIdxDirty = false
            previewAccessDirty = false
            return (i, l)
        }
        if let idxSnap {
            let data = Self.encodePackIndex(idxSnap)
            try? data.write(to: packIdxURL, options: .atomic)
        }
        if let lruSnap, let d = try? JSONEncoder().encode(lruSnap) {
            try? d.write(to: previewLRUURL, options: .atomic)
        }
    }

    private static let packMagic: UInt32 = 0x4B505248 // "HRPK"
    private static func encodePackIndex(_ map: [String: PackEntry]) -> Data {
        var out = Data()
        out.reserveCapacity(8 + map.count * 64)
        var m = packMagic, c = UInt32(map.count)
        withUnsafeBytes(of: &m) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &c) { out.append(contentsOf: $0) }
        for (id, e) in map {
            let idB = Array(id.utf8), nB = Array(e.name.utf8)
            var il = UInt16(idB.count), nl = UInt16(nB.count), off = e.offset, len = e.length
            withUnsafeBytes(of: &il) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &nl) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &off) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
            out.append(contentsOf: idB)
            out.append(contentsOf: nB)
        }
        return out
    }
    private static func decodePackIndex(_ data: Data) -> [String: PackEntry]? {
        guard data.count >= 8 else { return nil }
        return data.withUnsafeBytes { raw in
            guard raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self) == packMagic else { return nil }
            let count = Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            var map: [String: PackEntry] = [:]
            map.reserveCapacity(count)
            var pos = 8
            for _ in 0..<count {
                guard pos + 16 <= data.count else { return nil }
                let il = Int(raw.loadUnaligned(fromByteOffset: pos, as: UInt16.self))
                let nl = Int(raw.loadUnaligned(fromByteOffset: pos + 2, as: UInt16.self))
                let off = raw.loadUnaligned(fromByteOffset: pos + 4, as: UInt64.self)
                let len = raw.loadUnaligned(fromByteOffset: pos + 12, as: UInt32.self)
                pos += 16
                guard pos + il + nl <= data.count else { return nil }
                let id = String(decoding: raw[pos..<(pos + il)], as: UTF8.self); pos += il
                let name = String(decoding: raw[pos..<(pos + nl)], as: UTF8.self); pos += nl
                map[id] = PackEntry(name: name, offset: off, length: len)
            }
            return map
        }
    }

    private func name(_ id: String) -> String? {
        guard let h = ImageCache.shared.hash(id) else { return nil }
        let safe = String(h.prefix(12)).replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return "\(id)_\(safe)"
    }
    private func url(_ kind: Kind, _ name: String) -> URL {
        root.appendingPathComponent(kind.rawValue).appendingPathComponent(String(name.prefix(2))).appendingPathComponent(name)
    }

    /// Aktuelle Vorschau liegt auf dem iPhone?
    func has(_ kind: Kind, _ id: String) -> Bool {
        guard let n = name(id) else { return false }
        lock.lock(); defer { lock.unlock() }
        if kind == .thumbnail, packEntries[id]?.name == n { return true }
        return keys[kind]?[id] == n
    }

    func data(_ kind: Kind, _ id: String) -> Data? {
        guard let n = name(id) else { return nil }
        if kind == .thumbnail {
            let (pe, fd): (PackEntry?, Int32) = lock.withLock { (packEntries[id], packReadFD) }
            if let pe, pe.name == n, fd >= 0, pe.length > 0 {
                var buf = Data(count: Int(pe.length))
                let ok = buf.withUnsafeMutableBytes { dst -> Bool in
                    guard let base = dst.baseAddress else { return false }
                    var readTotal = 0
                    while readTotal < Int(pe.length) {
                        let r = pread(fd, base.advanced(by: readTotal), Int(pe.length) - readTotal, off_t(pe.offset) + off_t(readTotal))
                        if r <= 0 { return false }
                        readTotal += r
                    }
                    return true
                }
                if ok { return buf }
            }
            // Fallback to legacy per-file thumbnail
            guard lock.withLock({ keys[.thumbnail]?[id] == n }) else { return nil }
            return try? Data(contentsOf: url(.thumbnail, n))
        }
        guard lock.withLock({ keys[.preview]?[id] == n }) else { return nil }
        let u = url(.preview, n)
        // Track LRU in memory instead of synchronous `setAttributes([.modificationDate:])` on every read!
        let now = UInt32(max(0, Date().timeIntervalSince1970))
        lock.withLock { previewAccess[id] = now; previewAccessDirty = true }
        scheduleFlush()
        return try? Data(contentsOf: u)
    }

    func store(_ kind: Kind, _ id: String, _ d: Data) {
        guard let n = name(id), !d.isEmpty else { return }
        if kind == .thumbnail {
            packWriteQueue.async { [weak self] in
                guard let self else { return }
                let (wh, oldLegacy) = self.lock.withLock { (self.packWriteHandle, self.keys[.thumbnail]?[id]) }
                let handle: FileHandle?
                if let wh { handle = wh } else {
                    if !FileManager.default.fileExists(atPath: self.packURL.path) {
                        FileManager.default.createFile(atPath: self.packURL.path, contents: nil)
                    }
                    handle = FileHandle(forWritingAtPath: self.packURL.path)
                    _ = try? handle?.seekToEnd()
                    self.lock.withLock {
                        self.packWriteHandle = handle
                        if self.packReadFD < 0 { self.packReadFD = open(self.packURL.path, O_RDONLY) }
                    }
                }
                guard let handle else { return }
                let off: UInt64 = (try? handle.offset()) ?? self.lock.withLock { self.packSize }
                guard (try? handle.write(contentsOf: d)) != nil else { return }
                let len = UInt32(d.count)
                var legacyOldSize = 0
                if let oldLegacy {
                    let ou = self.url(.thumbnail, oldLegacy)
                    legacyOldSize = (try? ou.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    try? FileManager.default.removeItem(at: ou)
                }
                var needCompact = false
                self.lock.withLock {
                    if let prev = self.packEntries[id] { self.packDeadBytes &+= UInt64(prev.length) }
                    self.packEntries[id] = PackEntry(name: n, offset: off, length: len)
                    self.packSize = max(self.packSize, off &+ UInt64(len))
                    self.packIdxDirty = true
                    if oldLegacy != nil {
                        self.keys[.thumbnail]?[id] = nil
                        self.sizes[.thumbnail] = max(0, (self.sizes[.thumbnail] ?? 0) - legacyOldSize)
                    }
                    needCompact = self.packDeadBytes > (32 << 20) && self.packDeadBytes > self.packSize / 3
                }
                self.scheduleFlush()
                if needCompact { self.compactPack() }
            }
            return
        }
        let u = url(.preview, n)
        lock.lock(); let oldName = keys[.preview]?[id]; lock.unlock()
        let oldSize = oldName.flatMap { (try? url(.preview, $0).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 } ?? 0
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? d.write(to: u, options: .atomic)) != nil else { return }
        let now = UInt32(max(0, Date().timeIntervalSince1970))
        lock.lock()
        keys[.preview, default: [:]][id] = n
        sizes[.preview, default: 0] += d.count - oldSize
        previewAccess[id] = now
        previewAccessDirty = true
        lock.unlock()
        scheduleFlush()
        if let oldName, oldName != n {
            try? FileManager.default.removeItem(at: url(.preview, oldName))
        }
    }

    private func compactPack() {
        let tmp = root.appendingPathComponent("thumbs.pack.tmp")
        let (entries, rfd) = lock.withLock { (packEntries, packReadFD) }
        guard rfd >= 0 else { return }
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        guard let out = FileHandle(forWritingAtPath: tmp.path) else { return }
        var newEntries: [String: PackEntry] = [:]
        newEntries.reserveCapacity(entries.count)
        var cursor: UInt64 = 0
        for (id, e) in entries where e.length > 0 {
            var buf = Data(count: Int(e.length))
            let ok = buf.withUnsafeMutableBytes { dst -> Bool in
                guard let base = dst.baseAddress else { return false }
                return pread(rfd, base, Int(e.length), off_t(e.offset)) == Int(e.length)
            }
            guard ok, (try? out.write(contentsOf: buf)) != nil else { try? out.close(); try? FileManager.default.removeItem(at: tmp); return }
            newEntries[id] = PackEntry(name: e.name, offset: cursor, length: e.length)
            cursor &+= UInt64(e.length)
        }
        try? out.close()
        let oldFD = lock.withLock { let f = packReadFD; packReadFD = -1; try? packWriteHandle?.close(); packWriteHandle = nil; return f }
        if oldFD >= 0 { close(oldFD) }
        try? FileManager.default.removeItem(at: packURL)
        try? FileManager.default.moveItem(at: tmp, to: packURL)
        let nfd = open(packURL.path, O_RDONLY)
        let nwh = FileHandle(forWritingAtPath: packURL.path)
        _ = try? nwh?.seekToEnd()
        lock.withLock {
            packEntries = newEntries
            packSize = cursor
            packDeadBytes = 0
            packReadFD = nfd
            packWriteHandle = nwh
            packIdxDirty = true
        }
        flushMetadata()
    }

    func count(_ kind: Kind) -> Int {
        lock.lock(); defer { lock.unlock() }
        if kind == .thumbnail { return packEntries.count + (keys[.thumbnail]?.count ?? 0) }
        return keys[kind]?.count ?? 0
    }
    /// Nur Vorschauen von Objekten, die noch in der Mediathek sind (gelöschte/fremde zählen nicht mit – sonst
    /// stand dort „89 760 von 56 885“, GitHub #51)
    func count(_ kind: Kind, among ids: Set<String>) -> Int {
        lock.lock(); defer { lock.unlock() }
        if kind == .thumbnail {
            let p = packEntries.keys.reduce(0) { ids.contains($1) ? $0 + 1 : $0 }
            let l = keys[.thumbnail]?.keys.reduce(0) { ids.contains($1) && packEntries[$1] == nil ? $0 + 1 : $0 } ?? 0
            return p + l
        }
        return keys[kind]?.keys.reduce(0) { ids.contains($1) ? $0 + 1 : $0 } ?? 0
    }
    func bytes(_ kind: Kind) -> Int {
        lock.lock(); defer { lock.unlock() }
        if kind == .thumbnail { return Int(packSize > packDeadBytes ? packSize - packDeadBytes : 0) + (sizes[.thumbnail] ?? 0) }
        return sizes[kind] ?? 0
    }

    /// Große Vorschauen über der Grenze: die am längsten nicht angesehenen zuerst löschen (in-memory LRU + mtime fallback).
    func evict(_ kind: Kind, limit: Int) {
        guard kind == .preview, bytes(kind) > limit else { return }
        let dir = root.appendingPathComponent(kind.rawValue)
        let lru = lock.withLock { previewAccess }
        var files: [(URL, String, UInt32, Int)] = []
        if let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) {
            for case let u as URL in e where !u.hasDirectoryPath {
                let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let name = u.lastPathComponent
                let id = name.firstIndex(of: "_").map { String(name[..<$0]) } ?? ""
                let fallback = UInt32(max(0, (v?.contentModificationDate ?? .distantPast).timeIntervalSince1970))
                files.append((u, id, lru[id] ?? fallback, v?.fileSize ?? 0))
            }
        }
        var total = files.reduce(0) { $0 + $1.3 }
        var evicted: [String] = []
        for (u, id, _, s) in files.sorted(by: { $0.2 < $1.2 }) where total > limit {
            try? FileManager.default.removeItem(at: u); total -= s
            if !id.isEmpty { evicted.append(id) }
        }
        lock.withLock {
            for id in evicted { keys[.preview]?[id] = nil; previewAccess[id] = nil }
            sizes[.preview] = total
            if !evicted.isEmpty { previewAccessDirty = true }
        }
        scheduleFlush()
    }

    func clear() {
        packWriteQueue.sync {
            let oldFD = lock.withLock {
                let f = packReadFD; packReadFD = -1
                try? packWriteHandle?.close(); packWriteHandle = nil
                packEntries = [:]; packSize = 0; packDeadBytes = 0; packIdxDirty = false
                previewAccess = [:]; previewAccessDirty = false
                flushTimer?.cancel(); flushTimer = nil
                return f
            }
            if oldFD >= 0 { close(oldFD) }
            try? FileManager.default.removeItem(at: packURL)
            try? FileManager.default.removeItem(at: packIdxURL)
            try? FileManager.default.removeItem(at: previewLRUURL)
            for k in Kind.allCases {
                let d = root.appendingPathComponent(k.rawValue)
                try? FileManager.default.removeItem(at: d)
                try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            }
            lock.withLock { keys = [:]; sizes = [:] }
        }
    }
}

/// Ist der eigene Server gerade erreichbar? (aus den echten Anfragen, nicht geraten) + WLAN ja/nein.
@MainActor @Observable
final class Connectivity {
    static let shared = Connectivity()
    private(set) var serverOffline = false
    private(set) var onWiFi = false
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { p in
            let wifi = p.status == .satisfied && !p.isExpensive && !p.isConstrained
            Task { @MainActor in
                Connectivity.shared.onWiFi = wifi
                if p.status != .satisfied { Connectivity.shared.serverOffline = true }
                OfflineSync.shared.kick()
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    nonisolated static func report(_ error: Error?) {
        let offline: Bool
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .timedOut, .networkConnectionLost, .dnsLookupFailed,
                 .secureConnectionFailed, .internationalRoamingOff, .dataNotAllowed: offline = true
            default: return
            }
        } else if error == nil { offline = false } else { return }
        Task { @MainActor in
            if Connectivity.shared.serverOffline != offline { Connectivity.shared.serverOffline = offline }
        }
    }
}

/// Füllt den Offline-Speicher im Hintergrund: erst alle kleinen Vorschauen (~1 GB), dann die großen.
/// Nur im WLAN, nur solange die App offen ist oder der nächtliche Hintergrund-Auftrag läuft.
@MainActor @Observable
final class OfflineSync {
    static let shared = OfflineSync()
    var enabled = UserDefaults.standard.object(forKey: "offline.enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "offline.enabled"); kick() }
    }
    /// Für Nicht-MainActor-Code (Bild-Cache): Offline-Speicher eingeschaltet?
    nonisolated static var enabledFlag: Bool { UserDefaults.standard.object(forKey: "offline.enabled") as? Bool ?? true }
    /// Grenze für große Vorschauen in GB: Standard 2 GB (nur beim Ansehen on-demand LRU, kein Hintergrund-Crawl).
    /// 0 = alle (Voll-Offline im Hintergrund vorladen), -1 = keine.
    var previewLimitGB = UserDefaults.standard.object(forKey: "offline.previewGB") as? Int ?? 2 {
        didSet { UserDefaults.standard.set(previewLimitGB, forKey: "offline.previewGB"); kick() }
    }
    private(set) var running = false
    private(set) var note = ""
    /// Beim Scrollen/Zoomen keine Hintergrund-Downloads (Verbindungen und Rechenzeit gehören dann den Kacheln)
    @ObservationIgnored private var busyUntil = Date.distantPast
    func userBusy(_ on: Bool) { busyUntil = on ? .distantFuture : Date().addingTimeInterval(1) }
    /// Statistik für die Einstellungen (wird beim Laufen nachgeführt)
    private(set) var thumbs = 0
    private(set) var previews = 0
    private(set) var thumbBytes = 0
    private(set) var previewBytes = 0
    private(set) var total = 0
    @ObservationIgnored weak var timeline: TimelineStore?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// iPhone muss mindestens so viel frei behalten
    static let minFree: Int64 = 10 << 30

    func refreshStats() {
        let s = OfflineStore.shared
        let all = timeline?.allLoaded ?? []
        if all.count != idSet.count { idSet = Set(all.map(\.id)) }
        thumbs = s.count(.thumbnail, among: idSet); previews = s.count(.preview, among: idSet)
        thumbBytes = s.bytes(.thumbnail); previewBytes = s.bytes(.preview)
        total = all.count
    }
    @ObservationIgnored private var idSet: Set<String> = []

    /// Bei Bedarf starten (WLAN da, eingeschaltet, Zeitleiste geladen); stoppt selbst ohne WLAN.
    func kick() {
        guard enabled, Connectivity.shared.onWiFi, !Connectivity.shared.serverOffline, task == nil,
              let t = timeline, !t.allLoaded.isEmpty, !t.restoring, OfflineStore.shared.ready else { return }
        // Kurze Ruhephase nach dem Start, damit der Hintergrund-Abgleich nie den Start bremst
        if busyUntil < Date() { busyUntil = Date().addingTimeInterval(3) }
        task = Task { await run(t); task = nil; running = false }
    }
    func stop() { task?.cancel(); task = nil; running = false }

    private func freeSpace() -> Int64 {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return (try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
    }

    /// Nachts im Hintergrund-Auftrag (nach dem Backup): laufen lassen, bis fertig oder iOS abbricht.
    func runAndWait() async {
        kick()
        while let t = task { await t.value }
    }

    private func run(_ t: TimelineStore) async {
        running = true
        await t.loadAll()                     // Offline braucht die ganze Zeitleiste, nicht nur Angesehenes
        let s = OfflineStore.shared
        // Neueste zuerst – das schaut man am häufigsten an
        let all = t.allLoaded.reversed().map(\.id)
        for kind in OfflineStore.Kind.allCases {
            if kind == .preview {
                // -1 = keine; >0 =按需 LRU 上限（默认 2 GB），后台绝不静默全库爬取大图预览！
                // 仅当用户显式选 „Alle“ (0) 时才在后台预热全量预览。
                if previewLimitGB < 0 { s.evict(.preview, limit: 0); refreshStats(); continue }
                if previewLimitGB > 0 { s.evict(.preview, limit: previewLimitGB << 30); refreshStats(); continue }
            }
            // 80 000 Prüfungen im Hintergrund (auf dem Hauptthread ≈ 1 s Hänger)
            let todo = await Task.detached(priority: .utility) {
                all.filter { ImageCache.shared.hash($0) != nil && !s.has(kind, $0) }
            }.value
            guard !todo.isEmpty else { refreshStats(); continue }
            note = kind == .thumbnail ? String(localized: "Kleine Vorschauen") : String(localized: "Große Vorschauen")
            let batchSize = kind == .thumbnail ? 2 : 4   // 低并发保底，不抢占前台 16 条通道
            var i = 0
            while i < todo.count {
                while Date() < busyUntil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(300)) }
                if Task.isCancelled || !enabled || !Connectivity.shared.onWiFi || Connectivity.shared.serverOffline { note = ""; return }
                if freeSpace() < Self.minFree { note = String(localized: "iPhone-Speicher fast voll – pausiert"); return }
                let batch = Array(todo[i..<min(todo.count, i + batchSize)]); i += batch.count
                await withTaskGroup(of: Void.self) { g in
                    for id in batch { g.addTask { await ImageCache.shared.fetchToStore(id, kind) } }
                }
                if i % 200 < batchSize { refreshStats() }
            }
            refreshStats()
        }
        note = ""
    }
}
