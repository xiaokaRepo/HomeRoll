import SwiftUI

struct DayGroup: Identifiable, Hashable, Sendable {
    let day: Date
    let assets: [Asset]
    var id: Date { day }
    var place: String? {
        Dictionary(grouping: assets.compactMap(\.city), by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key
    }
    /// Ort, sonst Wochentag – wie die Tageskarten in Apple Fotos.
    var title: String { place ?? Fmt.weekday.string(from: day) }
    var subtitle: String {
        (place != nil ? Fmt.weekdayDay.string(from: day) : Fmt.dayMonthYear.string(from: day)).uppercased()
    }
    var keyAsset: Asset {
        assets.first(where: { $0.isImage && ImageCache.shared.hash($0.id) != nil }) ?? assets.first(where: \.isImage) ?? assets[0]
    }
}

/// Ein Monat der Zeitleiste – eigenes Observable, damit das Nachladen eines Monats nur dessen Ansichten neu zeichnet
/// (bei 80 000 Fotos in 116 Monaten sonst 116 × alles neu = Sekunden-Hänger).
@MainActor @Observable
final class BucketData {
    private(set) var assets: [Asset]?
    private(set) var days: [DayGroup] = []
    /// Objekte ohne Server-Vorschau (kein thumbhash) → Monat wird später erneut abgefragt.
    @ObservationIgnored private(set) var missing = 0
    /// Zuletzt angezeigt (Wächter fragt zuerst die Monate nach, die man gerade ansieht).
    @ObservationIgnored var touched = Date.distantPast
    func refreshMissing() {
        missing = (assets ?? []).reduce(0) { $0 + (ImageCache.shared.isMissing($1.id) ? 1 : 0) }
    }
    func set(_ a: [Asset], days d: [DayGroup]? = nil) {
        assets = a
        missing = a.reduce(0) { $0 + (ImageCache.shared.isMissing($1.id) ? 1 : 0) }
        days = d ?? Self.group(a)
    }
    /// Tage eines Monats (O(1) Ganzzahl-Tagesschlüssel statt Calendar.startOfDay).
    nonisolated static func group(_ a: [Asset]) -> [DayGroup] {
        var buckets: [Int: [Asset]] = [:]
        for item in a {
            buckets[DateParsing.wallDayKey(item.date), default: []].append(item)
        }
        return buckets.keys.sorted().map { DayGroup(day: DateParsing.wallDayStart($0), assets: buckets[$0]!) }
    }
}

/// Lädt die Zeitleiste monatsweise (Immich-Buckets) und hält sie im Speicher.
@MainActor @Observable
final class TimelineStore {
    /// Älteste zuerst – die Mediathek zeigt wie Apple Fotos das Neueste unten.
    private(set) var buckets: [TimeBucket] = [] { didSet { contentRevision += 1 } }
    @ObservationIgnored private var data: [String: BucketData] = [:]
    private(set) var loading = false
    var error: String?
    @ObservationIgnored private var inFlight: Set<String> = []

    /// Alle geladenen Objekte (älteste zuerst) und das Raster für „Alle“ – gebündelt neu gebaut, nicht je Monat.
    private(set) var allLoaded: [Asset] = []
    private(set) var gridCells: [GridItemRef] = []
    @ObservationIgnored private(set) var gridIndex: [String: Int] = [:]
    /// Zählt jede Neuberechnung – Ansichten mit teuren Ableitungen (Reisen, Letzte Tage) hängen daran.
    private(set) var version = 0
    @ObservationIgnored private var rebuildPending = false
    /// Zählt Inhaltsänderungen; ist der gebündelte Stand schon aktuell, wird nicht neu gebaut (Idee aus dem Fork vands2013)
    @ObservationIgnored private var contentRevision = 0
    @ObservationIgnored private var builtRevision = -1

    var totalCount: Int { buckets.reduce(0) { $0 + $1.count } }

    /// Neue iPhone-Fotos, die noch nicht auf dem Server sind (LocalPending) – stehen am Ende des Rasters „Alle“.
    /// Nicht in `allLoaded`: Sammlungen, Suche usw. arbeiten nur mit Server-Objekten.
    @ObservationIgnored private(set) var localAssets: [Asset] = []
    func setLocal(_ a: [Asset]) {
        guard a != localAssets else { return }
        localAssets = a
        scheduleRebuild()
    }

    /// Objekt per Kennung über das Raster-Verzeichnis – `allLoaded.filter` ging bei 85 000 Objekten jedes Mal alle
    /// durch (gemessen ~25 ms für „Zuletzt angesehen“ je Tastendruck, ~7 ms je Auswahl-Änderung).
    func asset(_ id: String) -> Asset? {
        guard let i = gridIndex[id], i < gridCells.count, case .asset(let a, _) = gridCells[i] else { return nil }
        return a
    }
    /// Mehrere Objekte in Zeitleisten-Reihenfolge (älteste zuerst, wie `allLoaded.filter`), ohne Doppelte.
    func assets(_ ids: some Sequence<String>) -> [Asset] {
        Set(ids.compactMap { gridIndex[$0] }).sorted().compactMap { i in
            guard i < gridCells.count, case .asset(let a, _) = gridCells[i] else { return nil }
            return a
        }
    }

    var years: [Int] {
        Array(Set(buckets.map(\.year))).sorted()
    }

    func buckets(inYear y: Int) -> [TimeBucket] {
        buckets.filter { $0.year == y }
    }

    /// Monatsdaten (beobachtet nur diesen Monat).
    func bucket(_ b: String) -> BucketData {
        if let d = data[b] { return d }
        let d = BucketData(); data[b] = d; return d
    }
    func assets(_ b: String) -> [Asset]? { bucket(b).assets }
    func days(in b: String) -> [DayGroup] { bucket(b).days }

    // MARK: Zeitleiste auf dem iPhone (sofort da beim Start, auch offline)

    /// Konto, zu dem der Speicher gehört (aus /users/me, siehe RootView).
    @ObservationIgnored private var user = UserDefaults.standard.string(forKey: "timeline.user") ?? ""
    /// Angemeldetes Konto (für Daten, die je Konto getrennt sein müssen, z. B. Rückblicke)
    var account: String { user }
    @ObservationIgnored private var restored = false
    /// Zählt Kontowechsel – ein noch laufendes Einlesen des alten Kontos darf danach nichts mehr eintragen
    @ObservationIgnored private var generation = 0
    /// Liest gerade den gespeicherten Stand ein (Offline-Abgleich wartet darauf, sonst lädt er alles doppelt).
    @ObservationIgnored private(set) var restoring = false
    private var cacheDir: URL? {
        guard !user.isEmpty else { return nil }
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("timeline-\(user)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private var snapshotURL: URL? { cacheDir?.appendingPathComponent("timeline.bin") }
    private func file(_ b: String) -> URL? { cacheDir?.appendingPathComponent("b-\(b).json") }
    private func forget(_ b: String) {
        if let f = file(b) { try? FileManager.default.removeItem(at: f) }
        scheduleSnapshotSave()
    }
    @ObservationIgnored private var snapshotSaveTask: Task<Void, Never>?
    private func scheduleSnapshotSave() {
        guard let url = snapshotURL else { return }
        let gen = generation
        snapshotSaveTask?.cancel()
        snapshotSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, self.generation == gen, !Task.isCancelled else { return }
            let bs = self.buckets
            let lists = bs.map { self.data[$0.timeBucket]?.assets }
            let hashes = bs.flatMap { self.data[$0.timeBucket]?.assets ?? [] }.reduce(into: [String: String]()) { acc, a in
                if let h = ImageCache.shared.hash(a.id) { acc[a.id] = h }
            }
            await Task.detached(priority: .utility) {
                if let bin = TimelineSnapshot.encode(buckets: bs, lists: lists, hashes: hashes) {
                    try? bin.write(to: url, options: .atomic)
                }
            }.value
        }
    }

    /// Anderes Konto angemeldet → Speicher dieses Kontos verwenden, Anzeige neu aufbauen.
    /// Gibt true zurück, wenn dabei schon neu geladen wurde.
    @discardableResult func setUser(_ id: String) async -> Bool {
        guard id != user else { return false }
        let first = user.isEmpty
        user = id; UserDefaults.standard.set(id, forKey: "timeline.user")
        // Erster Start: angezeigt wird schon dieses Konto → nur speichern, nicht neu aufbauen.
        if first { await reload(); return true }
        generation += 1
        loadAllTask?.cancel(); loadAllTask = nil
        buckets = []; data = [:]; restored = false
        await rebuildNow()
        await reload()
        return true
    }

    /// Nur den auf dem iPhone gespeicherten Stand zeigen (sofort, auch offline) – vom Server wird erst geladen,
    /// wenn feststeht, welches Konto angemeldet ist (sonst mischt sich nach einem Kontowechsel der alte Speicher ein).
    func showCached() async { await restore() }

    /// Gespeicherte Zeitleiste: zuerst Ein-Datei-Binär-Snapshot (`timeline.bin`, mmap), sonst Einmal-Migration aus
    /// alten `b-*.json`-Dateien. Die 2 neuesten Monate stehen sofort (0 ms bis zum ersten Bild), der Rest folgt im Hintergrund.
    private func restore() async {
        guard !restored, let dir = cacheDir else { return }
        restored = true
        let gen = generation

        if let snapURL = snapshotURL,
           let mapped = try? Data(contentsOf: snapURL, options: .mappedIfSafe),
           let header = TimelineSnapshot.readHeader(mapped) {
            if buckets.isEmpty { buckets = header.buckets.sorted { $0.timeBucket < $1.timeBucket } }
            restoring = true
            let allKeys = buckets.map(\.timeBucket)
            let newestTwo = Array(allKeys.suffix(2))
            // Die 2 neuesten Monate sofort dekodieren → erstes Rasterbild steht ohne JSON-Overhead
            let immediate = TimelineSnapshot.decodeBuckets(mapped, keys: Set(newestTwo))
            for (k, a, days, hashes) in immediate {
                if !hashes.isEmpty { ImageCache.shared.setHashesBatch(hashes) }
                if bucket(k).assets == nil { bucket(k).set(a, days: days) }
            }
            if !immediate.isEmpty {
                let bs = buckets, lists = bs.map { data[$0.timeBucket]?.assets }, local = localAssets
                let (all, cells, idx) = Self.build(bs, lists, local)
                allLoaded = all; gridCells = cells; gridIndex = idx
                builtRevision = contentRevision
                version += 1
            }
            let remainingKeys = Set(allKeys.dropLast(min(2, allKeys.count)))
            Task { [weak self] in
                guard !remainingKeys.isEmpty else {
                    self?.restoring = false
                    PerfLog.mark("mmap Snapshot (sofort): \(self?.allLoaded.count ?? 0) Objekte")
                    OfflineSync.shared.kick()
                    return
                }
                let decoded = await Task.detached(priority: .userInitiated) {
                    TimelineSnapshot.decodeBuckets(mapped, keys: remainingKeys)
                }.value
                guard let self, self.generation == gen else { return }
                var hashBatch: [(id: String, hash: String?, video: Bool)] = []
                for (k, a, days, hashes) in decoded {
                    hashBatch.append(contentsOf: hashes)
                    guard self.bucket(k).assets == nil else { continue }
                    if let n = self.buckets.first(where: { $0.timeBucket == k })?.count, n != a.count {
                        Task { await self.load(k) }; continue
                    }
                    self.bucket(k).set(a, days: days)
                }
                if !hashBatch.isEmpty { ImageCache.shared.setHashesBatch(hashBatch) }
                self.contentRevision += 1
                await self.rebuildNow()
                self.restoring = false
                PerfLog.mark("mmap Snapshot: \(self.allLoaded.count) Objekte")
                OfflineSync.shared.kick()
            }
            return
        }

        // Legacy-Fallback: alte `buckets.json` + `b-*.json` Dateien einmalig einlesen und als `timeline.bin` speichern
        guard let raw = try? Data(contentsOf: dir.appendingPathComponent("buckets.json")),
              let b = try? JSONDecoder().decode([TimeBucket].self, from: raw) else { return }
        if buckets.isEmpty { buckets = b.sorted { $0.timeBucket < $1.timeBucket } }
        let files = buckets.reversed().compactMap { t in file(t.timeBucket).map { (t.timeBucket, $0) } }
        restoring = true
        var refresh = 24
        Task { [weak self] in
            let stream = AsyncStream<(String, [Asset], [DayGroup])> { cont in
                Task.detached(priority: .userInitiated) {
                    await withTaskGroup(of: Void.self) { g in
                        var running = 0
                        for (k, f) in files {
                            if running >= 4 { await g.next(); running -= 1 }
                            g.addTask {
                                if let d = try? Data(contentsOf: f), let a = ImmichClient.decodeBucket(d) { cont.yield((k, a, BucketData.group(a))) }
                            }
                            running += 1
                        }
                    }
                    cont.finish()
                }
            }
            for await (k, a, days) in stream {
                guard let self, self.generation == gen else { return }
                guard self.bucket(k).assets == nil else { continue }
                if let n = self.buckets.first(where: { $0.timeBucket == k })?.count, n != a.count {
                    self.forget(k); Task { await self.load(k) }; continue
                }
                self.bucket(k).set(a, days: days); self.scheduleRebuild()
                if self.bucket(k).missing > 0, refresh > 0 { refresh -= 1; Task { await self.load(k, force: true) } }
            }
            guard let self, self.generation == gen else { return }
            self.restoring = false
            self.scheduleSnapshotSave()
            PerfLog.mark("aus Legacy-JSON migriert: \(self.allLoaded.count) Objekte")
            OfflineSync.shared.kick()
        }
    }

    func reload() async {
        loading = true; defer { loading = false }
        await restore()
        do {
            let raw = try await ImmichClient.shared.bucketsData()
            let b = try JSONDecoder().decode([TimeBucket].self, from: raw).sorted { $0.timeBucket < $1.timeBucket }
            let old = Dictionary(buckets.map { ($0.timeBucket, $0.count) }, uniquingKeysWith: { a, _ in a })
            if buckets != b { buckets = b }
            let keep = Set(b.map(\.timeBucket))
            for k in data.keys where !keep.contains(k) { forget(k) }
            // auch Monatsdateien, die noch nicht eingelesen sind
            if let dir = cacheDir, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
                for n in names where n.hasPrefix("b-") && n.hasSuffix(".json") && !keep.contains(String(n.dropFirst(2).dropLast(5))) {
                    try? FileManager.default.removeItem(at: dir.appendingPathComponent(n))
                }
            }
            data = data.filter { keep.contains($0.key) }
            scheduleSnapshotSave()
            // Neu laden, was sich geändert haben kann: andere Anzahl, die 2 neuesten Monate, und einmal am Tag alles.
            // Auch gegen den tatsächlichen Inhalt prüfen (Server-Anzahl = gelieferte Objekte, nachgemessen):
            // ein Monat, der nicht zur Anzahl passt, ist veraltet oder gehört nicht zu diesem Konto.
            let daily = Date().timeIntervalSince(UserDefaults.standard.object(forKey: "timeline.full.\(user)") as? Date ?? .distantPast) > 86_400
            let newest = Set(b.suffix(2).map(\.timeBucket))
            for t in b where data[t.timeBucket]?.assets != nil {
                if daily || old[t.timeBucket] != t.count || data[t.timeBucket]?.assets?.count != t.count || newest.contains(t.timeBucket) {
                    inFlight.remove(t.timeBucket); await load(t.timeBucket, force: true)
                }
            }
            if daily { UserDefaults.standard.set(Date(), forKey: "timeline.full.\(user)") }
            error = nil
            await rebuildNow()
            startWatcher()
            OfflineSync.shared.kick()
        } catch { if buckets.isEmpty { self.error = error.localizedDescription } }
    }

    func load(_ b: String, force: Bool = false) async {
        bucket(b).touched = Date()
        guard force || bucket(b).assets == nil, !inFlight.contains(b) else { return }
        inFlight.insert(b); defer { inFlight.remove(b) }
        let gen = generation
        guard let d = try? await ImmichClient.shared.bucketData(b) else { return }
        let r = await Task.detached(priority: .userInitiated) { ImmichClient.decodeBucket(d).map { ($0, BucketData.group($0)) } }.value
        guard let (a, days) = r, gen == generation else { return }
        scheduleSnapshotSave()
        // Nur neue Vorschauen (thumbhash) → Kacheln melden sich selbst (.thumbChanged); das 80k-Raster nicht neu bauen
        if let old = bucket(b).assets, old == a { bucket(b).refreshMissing(); return }
        bucket(b).set(a, days: days)
        scheduleRebuild()
    }

    /// Gerade sichtbar (Raster meldet das) – für den Vorschau-Wächter.
    func touch(_ b: String) { data[b]?.touched = Date() }

    /// Solange der Server Vorschauen rechnet: alle 45 s die zuletzt angesehenen Monate mit fehlenden Vorschauen
    /// neu abfragen; neue thumbhashes lösen `.thumbChanged` aus → die Kacheln laden ihr Bild von selbst.
    @ObservationIgnored private var watcher: Task<Void, Never>?
    private func startWatcher() {
        guard watcher == nil else { return }
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(45))
                guard let self else { return }
                let due = self.data.filter { $0.value.missing > 0 && Date().timeIntervalSince($0.value.touched) < 600 }
                    .sorted { $0.value.touched > $1.value.touched }.prefix(4).map(\.key)
                for b in due { await self.load(b, force: true) }
            }
        }
    }

    /// Alles laden (für Sammlungen, Reisen, Medienarten).
    /// Mehrere Aufrufer (Sammlungen, Suche, Offline …) teilen sich einen Durchlauf: sonst übersprang der zweite die
    /// gerade ladenden Monate (inFlight) und rechnete mit einer halben Mediathek weiter. Idee aus dem Fork vands2013.
    func loadAll() async {
        // läuft schon einer: mitwarten (ein abgebrochener alter nach Kontowechsel endet sofort → dann selbst laden)
        while let running = loadAllTask { await running.value; if loadAllTask == running { break } }
        guard buckets.contains(where: { bucket($0.timeBucket).assets == nil }) else { return }
        let gen = generation
        let task = Task { @MainActor in
            let t = Date(); defer { PerfLog.mark(String(format: "Alles geladen in %.1f s, %d Objekte", Date().timeIntervalSince(t), allLoaded.count)) }
            await withTaskGroup(of: Void.self) { g in
                var running = 0
                for b in buckets where bucket(b.timeBucket).assets == nil {
                    guard gen == generation else { break }
                    if running >= 6 { await g.next(); running -= 1 }
                    g.addTask { await self.load(b.timeBucket) }
                    running += 1
                }
            }
            // Monate, die schon jemand anderes lädt (Raster), hat load() übersprungen → kurz auf sie warten
            for _ in 0..<200 where gen == generation && buckets.contains(where: { bucket($0.timeBucket).assets == nil && inFlight.contains($0.timeBucket) }) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if gen == generation { await rebuildNow() }
        }
        loadAllTask = task
        await task.value
        if loadAllTask == task { loadAllTask = nil }
    }
    @ObservationIgnored private var loadAllTask: Task<Void, Never>?

    /// Höchstens alle 0,8 s neu bündeln, solange noch Monate eintreffen.
    private func scheduleRebuild() {
        contentRevision += 1
        guard !rebuildPending else { return }
        rebuildPending = true
        Task { try? await Task.sleep(for: .milliseconds(800)); await rebuildNow() }
    }

    /// Liste und Raster im Hintergrund neu bündeln (80 000 Objekte ≈ 50–150 ms – auf dem Hauptthread ein Ruckler
    /// bei jedem nachkommenden Monat). Nacheinander, damit ein älterer Lauf nie einen neueren überschreibt.
    @ObservationIgnored private var rebuildChain: Task<Void, Never>?
    private func rebuildNow() async {
        rebuildPending = false
        let prev = rebuildChain
        let t = Task { @MainActor in
            await prev?.value
            guard builtRevision != contentRevision else { return }
            let rev = contentRevision
            let bs = buckets, lists = bs.map { data[$0.timeBucket]?.assets }, local = localAssets
            let (all, cells, idx) = await Task.detached(priority: .userInitiated) { Self.build(bs, lists, local) }.value
            allLoaded = all; gridCells = cells; gridIndex = idx
            builtRevision = rev
            version += 1
            if !localAssets.isEmpty { LocalPending.shared.refresh() }
        }
        rebuildChain = t
        await t.value
    }

    private nonisolated static func build(_ bs: [TimeBucket], _ lists: [[Asset]?], _ local: [Asset] = []) -> ([Asset], [GridItemRef], [String: Int]) {
        let total = bs.reduce(0) { $0 + $1.count }
        var all: [Asset] = []; all.reserveCapacity(total)
        var cells: [GridItemRef] = []; cells.reserveCapacity(total)
        for (b, list) in zip(bs, lists) {
            if let list {
                all += list
                cells += list.map { .asset($0, bucket: b.timeBucket) }
            } else {
                cells += (0..<b.count).map { .placeholder(bucket: b.timeBucket, index: $0) }
            }
        }
        // iPhone-Fotos ohne Server-Gegenstück: die neuesten Aufnahmen → ganz unten wie in Fotos
        cells += local.sorted { $0.date < $1.date }.map { .asset($0, bucket: "local") }
        var idx: [String: Int] = [:]; idx.reserveCapacity(cells.count)
        for (i, c) in cells.enumerated() { idx[c.id] = i }
        return (all, cells, idx)
    }

    /// Änderungen aus der App: Monat im Speicher verwerfen, damit der nächste Start ihn frisch holt.
    func update(_ asset: Asset) {
        for (k, d) in data {
            if var list = d.assets, let i = list.firstIndex(where: { $0.id == asset.id }) {
                list[i] = asset; d.set(list); forget(k); scheduleRebuild(); return
            }
        }
    }

    func remove(_ id: String) {
        for (k, d) in data where d.assets?.contains(where: { $0.id == id }) == true {
            d.set(d.assets!.filter { $0.id != id }); forget(k)
        }
        scheduleRebuild()
    }

    /// Abmelden: Speicher auf dem iPhone löschen.
    func clearCache() {
        snapshotSaveTask?.cancel(); snapshotSaveTask = nil
        if let d = cacheDir { try? FileManager.default.removeItem(at: d) }
        user = ""; UserDefaults.standard.removeObject(forKey: "timeline.user")
        generation += 1
        loadAllTask?.cancel(); loadAllTask = nil
        buckets = []; data = [:]; restored = false
        allLoaded = []; gridCells = []; gridIndex = [:]; version += 1
    }
}

/// Compact single-file binary snapshot (`timeline.bin`, mmap-friendly) replacing 88–150 per-month JSON files.
/// Format: magic `"HRTB"` (4B) | version `1` (4B) | bucketCount (4B) | assetCount (4B) |
///         bucketTable (20B * B) | assetTable (48B * A) | stringPoolLen (4B) | stringPool | hashTable (4B+2B * A?) ->
///         Wait: simple sequential binary sections with explicit byte offsets for O(1) mmap random access.
nonisolated enum TimelineSnapshot {
    private static let magic: UInt32 = 0x42545248 // "HRTB" little-endian
    private static let version: UInt32 = 1

    struct Header {
        let buckets: [TimeBucket]
    }

    // 40-byte header
    private struct FileHeader {
        var magic: UInt32
        var version: UInt32
        var bucketCount: UInt32
        var assetCount: UInt32
        var bucketTableOffset: UInt32
        var assetTableOffset: UInt32
        var stringPoolOffset: UInt32
        var stringPoolLength: UInt32
        var liveTableOffset: UInt32
        var liveTableCount: UInt32
    }

    // 20-byte bucket entry
    private struct BucketEntry {
        var startIndex: UInt32
        var loadedCount: UInt32 // 0xFFFFFFFF = bucket not loaded yet
        var totalCount: UInt32
        var keyOffset: UInt32
        var keyLength: UInt16
        var pad: UInt16
    }

    // 52-byte fixed asset record (UInt32 indices avoid overflow on >65k-asset libraries)
    private struct AssetRecord {
        var id0: UInt64
        var id1: UInt64
        var date: Double
        var addedAt: Double // .nan = nil
        var ratio: Float
        var durationMs: Int32 // -1 = nil
        var cityIdx: UInt32 // 0 = nil, else 1-based into string table
        var countryIdx: UInt32 // 0 = nil
        var hashStrIdx: UInt32 // 0 = nil, else 1-based into string table
    }
    // Wait: we also need flags (isImage, isFavorite, isHidden, isLocked, non-UUID id, ownerId).
    // Keep a compact parallel 4-byte flags array + optional side-maps for owner/live/nonUUID strings (tiny!).
    private enum Flag {
        static let isImage: UInt8 = 1 << 0
        static let isFavorite: UInt8 = 1 << 1
        static let isHidden: UInt8 = 1 << 2
        static let isLocked: UInt8 = 1 << 3
        static let hasOwner: UInt8 = 1 << 4
        static let hasLive: UInt8 = 1 << 5
        static let nonUUID: UInt8 = 1 << 6
    }

    // Side-map entry (8 bytes: assetIndex, stringIdx)
    private struct SideEntry {
        var assetIndex: UInt32
        var strIdx: UInt32
    }

    static func encode(buckets: [TimeBucket], lists: [[Asset]?], hashes: [String: String]) -> Data? {
        guard !buckets.isEmpty else { return nil }
        var strings: [String] = []
        var stringIndex: [String: UInt32] = [:]
        var stringBytes: [UInt8] = []
        var stringOffsets: [(UInt32, UInt32)] = []

        func intern(_ s: String) -> UInt32 {
            if let existing = stringIndex[s] { return existing }
            let off = UInt32(stringBytes.count)
            let utf8 = Array(s.utf8)
            stringBytes.append(contentsOf: utf8)
            stringOffsets.append((off, UInt32(utf8.count)))
            let idx = UInt32(strings.count + 1) // 1-based; 0 = nil
            strings.append(s)
            stringIndex[s] = idx
            return idx
        }

        var bucketEntries: [BucketEntry] = []
        bucketEntries.reserveCapacity(buckets.count)
        var records: [AssetRecord] = []
        var flagsArr: [UInt8] = []
        var owners: [SideEntry] = []
        var lives: [SideEntry] = []
        var nonUUIDs: [SideEntry] = []

        for (b, list) in zip(buckets, lists) {
            let keyIdx = intern(b.timeBucket)
            let (kOff, kLen) = stringOffsets[Int(keyIdx - 1)]
            guard let list else {
                bucketEntries.append(BucketEntry(startIndex: UInt32(records.count), loadedCount: UInt32.max,
                                                 totalCount: UInt32(b.count), keyOffset: kOff, keyLength: UInt16(kLen), pad: 0))
                continue
            }
            let start = UInt32(records.count)
            for a in list {
                let recIdx = UInt32(records.count)
                var id0: UInt64 = 0, id1: UInt64 = 0
                var f: UInt8 = 0
                if a.isImage { f |= Flag.isImage }
                if a.isFavorite { f |= Flag.isFavorite }
                if a.isHidden { f |= Flag.isHidden }
                if a.isLocked { f |= Flag.isLocked }
                if let u = UUID(uuidString: a.id) {
                    withUnsafeBytes(of: u.uuid) { raw in
                        id0 = raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self)
                        id1 = raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
                    }
                } else {
                    f |= Flag.nonUUID
                    nonUUIDs.append(SideEntry(assetIndex: recIdx, strIdx: intern(a.id)))
                }
                if let o = a.ownerId, !o.isEmpty {
                    f |= Flag.hasOwner
                    owners.append(SideEntry(assetIndex: recIdx, strIdx: intern(o)))
                }
                if let l = a.livePhotoVideoId, !l.isEmpty {
                    f |= Flag.hasLive
                    lives.append(SideEntry(assetIndex: recIdx, strIdx: intern(l)))
                }
                let cityIdx = a.city.map { intern($0) } ?? 0
                let countryIdx = a.country.map { intern($0) } ?? 0
                let hashIdx = hashes[a.id].map { intern($0) } ?? 0
                records.append(AssetRecord(
                    id0: id0, id1: id1,
                    date: a.date.timeIntervalSince1970,
                    addedAt: a.addedAt?.timeIntervalSince1970 ?? .nan,
                    ratio: Float(a.ratio),
                    durationMs: a.durationMs.map { Int32($0) } ?? -1,
                    cityIdx: cityIdx, countryIdx: countryIdx, hashStrIdx: hashIdx
                ))
                flagsArr.append(f)
            }
            bucketEntries.append(BucketEntry(startIndex: start, loadedCount: UInt32(list.count),
                                             totalCount: UInt32(b.count), keyOffset: kOff, keyLength: UInt16(kLen), pad: 0))
        }

        // Encode string index table + raw UTF-8 pool + side tables into a contiguous Data buffer
        var out = Data()
        let hdrSize = MemoryLayout<FileHeader>.stride
        let bSize = bucketEntries.count * MemoryLayout<BucketEntry>.stride
        let rSize = records.count * MemoryLayout<AssetRecord>.stride
        let fSize = flagsArr.count
        let strCount = stringOffsets.count

        // Layout:
        // [FileHeader] [BucketEntry...] [AssetRecord...] [flags...] [pad to 4]
        // [strCount: UInt32] [(off:UInt32, len:UInt32) * strCount] [stringBytes...] [pad to 4]
        // [ownerCount: UInt32] [SideEntry...] [liveCount: UInt32] [SideEntry...] [nonUUIDCount: UInt32] [SideEntry...]
        out.reserveCapacity(hdrSize + bSize + rSize + fSize + strCount * 8 + stringBytes.count + (owners.count + lives.count + nonUUIDs.count) * 8 + 64)
        out.append(Data(count: hdrSize))

        let bucketOff = out.count
        bucketEntries.withUnsafeBytes { out.append(contentsOf: $0) }

        let assetOff = out.count
        records.withUnsafeBytes { out.append(contentsOf: $0) }
        out.append(contentsOf: flagsArr)
        while out.count % 4 != 0 { out.append(0) }

        let strOff = out.count
        var sc = UInt32(strCount)
        withUnsafeBytes(of: &sc) { out.append(contentsOf: $0) }
        for (o, l) in stringOffsets {
            var oo = o, ll = l
            withUnsafeBytes(of: &oo) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &ll) { out.append(contentsOf: $0) }
        }
        out.append(contentsOf: stringBytes)
        while out.count % 4 != 0 { out.append(0) }
        let strLen = out.count - strOff

        let sideOff = out.count
        for arr in [owners, lives, nonUUIDs] {
            var c = UInt32(arr.count)
            withUnsafeBytes(of: &c) { out.append(contentsOf: $0) }
            arr.withUnsafeBytes { out.append(contentsOf: $0) }
        }

        let hdr = FileHeader(
            magic: magic, version: version,
            bucketCount: UInt32(bucketEntries.count),
            assetCount: UInt32(records.count),
            bucketTableOffset: UInt32(bucketOff),
            assetTableOffset: UInt32(assetOff),
            stringPoolOffset: UInt32(strOff),
            stringPoolLength: UInt32(strLen),
            liveTableOffset: UInt32(sideOff),
            liveTableCount: UInt32(owners.count)
        )
        out.withUnsafeMutableBytes { buf in
            buf.storeBytes(of: hdr, toByteOffset: 0, as: FileHeader.self)
        }
        return out
    }

    static func readHeader(_ data: Data) -> Header? {
        guard data.count >= MemoryLayout<FileHeader>.stride else { return nil }
        return data.withUnsafeBytes { raw -> Header? in
            let hdr = raw.loadUnaligned(fromByteOffset: 0, as: FileHeader.self)
            guard hdr.magic == magic, hdr.version == version else { return nil }
            let strStart = Int(hdr.stringPoolOffset)
            guard strStart + 4 <= data.count else { return nil }
            let strCount = Int(raw.loadUnaligned(fromByteOffset: strStart, as: UInt32.self))
            let poolBase = strStart + 4 + strCount * 8
            guard poolBase <= data.count else { return nil }
            let bBase = Int(hdr.bucketTableOffset)
            var out: [TimeBucket] = []
            out.reserveCapacity(Int(hdr.bucketCount))
            for i in 0..<Int(hdr.bucketCount) {
                let off = bBase + i * MemoryLayout<BucketEntry>.stride
                guard off + MemoryLayout<BucketEntry>.stride <= data.count else { return nil }
                let e = raw.loadUnaligned(fromByteOffset: off, as: BucketEntry.self)
                let kStart = poolBase + Int(e.keyOffset)
                let kEnd = kStart + Int(e.keyLength)
                guard kEnd <= data.count else { return nil }
                let key = String(decoding: raw[kStart..<kEnd], as: UTF8.self)
                out.append(TimeBucket(timeBucket: key, count: Int(e.totalCount)))
            }
            return Header(buckets: out)
        }
    }

    static func decodeBuckets(_ data: Data, keys: Set<String>) -> [(String, [Asset], [DayGroup], [(id: String, hash: String?, video: Bool)])] {
        guard !keys.isEmpty, data.count >= MemoryLayout<FileHeader>.stride else { return [] }
        return data.withUnsafeBytes { raw -> [(String, [Asset], [DayGroup], [(id: String, hash: String?, video: Bool)])] in
            let hdr = raw.loadUnaligned(fromByteOffset: 0, as: FileHeader.self)
            guard hdr.magic == magic, hdr.version == version else { return [] }
            let strStart = Int(hdr.stringPoolOffset)
            let strCount = Int(raw.loadUnaligned(fromByteOffset: strStart, as: UInt32.self))
            let poolBase = strStart + 4 + strCount * 8

            func str(_ idx1: UInt32) -> String? {
                guard idx1 > 0, Int(idx1) <= strCount else { return nil }
                let tblOff = strStart + 4 + Int(idx1 - 1) * 8
                let o = Int(raw.loadUnaligned(fromByteOffset: tblOff, as: UInt32.self))
                let l = Int(raw.loadUnaligned(fromByteOffset: tblOff + 4, as: UInt32.self))
                let s = poolBase + o
                guard s + l <= data.count else { return nil }
                return String(decoding: raw[s..<(s + l)], as: UTF8.self)
            }

            // Read side tables (only if needed)
            var cursor = Int(hdr.liveTableOffset)
            func readSide() -> [UInt32: UInt32] {
                guard cursor + 4 <= data.count else { return [:] }
                let c = Int(raw.loadUnaligned(fromByteOffset: cursor, as: UInt32.self))
                cursor += 4
                var map: [UInt32: UInt32] = [:]
                map.reserveCapacity(c)
                for _ in 0..<c {
                    guard cursor + MemoryLayout<SideEntry>.stride <= data.count else { break }
                    let e = raw.loadUnaligned(fromByteOffset: cursor, as: SideEntry.self)
                    map[e.assetIndex] = e.strIdx
                    cursor += MemoryLayout<SideEntry>.stride
                }
                return map
            }
            let ownerMap = readSide()
            let liveMap = readSide()
            let nonUUIDMap = readSide()

            let bBase = Int(hdr.bucketTableOffset)
            let rBase = Int(hdr.assetTableOffset)
            let fBase = rBase + Int(hdr.assetCount) * MemoryLayout<AssetRecord>.stride

            var results: [(String, [Asset], [DayGroup], [(id: String, hash: String?, video: Bool)])] = []
            for bi in 0..<Int(hdr.bucketCount) {
                let beOff = bBase + bi * MemoryLayout<BucketEntry>.stride
                let be = raw.loadUnaligned(fromByteOffset: beOff, as: BucketEntry.self)
                guard be.loadedCount != UInt32.max else { continue }
                let kStart = poolBase + Int(be.keyOffset)
                let key = String(decoding: raw[kStart..<(kStart + Int(be.keyLength))], as: UTF8.self)
                guard keys.contains(key) else { continue }

                let count = Int(be.loadedCount)
                var assets: [Asset] = []
                assets.reserveCapacity(count)
                var hashes: [(id: String, hash: String?, video: Bool)] = []
                hashes.reserveCapacity(count)
                let startIdx = Int(be.startIndex)
                for j in 0..<count {
                    let idx = startIdx + j
                    let rec = raw.loadUnaligned(fromByteOffset: rBase + idx * MemoryLayout<AssetRecord>.stride, as: AssetRecord.self)
                    let f = raw[fBase + idx]
                    let idStr: String
                    if (f & Flag.nonUUID) != 0, let sIdx = nonUUIDMap[UInt32(idx)], let s = str(sIdx) {
                        idStr = s
                    } else {
                        var bytes: uuid_t = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
                        withUnsafeMutableBytes(of: &bytes) { dst in
                            dst.storeBytes(of: rec.id0, toByteOffset: 0, as: UInt64.self)
                            dst.storeBytes(of: rec.id1, toByteOffset: 8, as: UInt64.self)
                        }
                        idStr = UUID(uuid: bytes).uuidString.lowercased()
                    }
                    let isImage = (f & Flag.isImage) != 0
                    let th = str(rec.hashStrIdx)
                    hashes.append((idStr, th, !isImage))
                    let ownerId = (f & Flag.hasOwner) != 0 ? ownerMap[UInt32(idx)].flatMap(str) : nil
                    let liveId = (f & Flag.hasLive) != 0 ? liveMap[UInt32(idx)].flatMap(str) : nil
                    assets.append(Asset(
                        id: idStr,
                        isImage: isImage,
                        isFavorite: (f & Flag.isFavorite) != 0,
                        date: Date(timeIntervalSince1970: rec.date),
                        ratio: Double(rec.ratio),
                        durationMs: rec.durationMs >= 0 ? Int(rec.durationMs) : nil,
                        livePhotoVideoId: liveId,
                        city: rec.cityIdx > 0 ? str(rec.cityIdx) : nil,
                        country: rec.countryIdx > 0 ? str(rec.countryIdx) : nil,
                        addedAt: rec.addedAt.isNaN ? nil : Date(timeIntervalSince1970: rec.addedAt),
                        ownerId: ownerId,
                        isHidden: (f & Flag.isHidden) != 0,
                        isLocked: (f & Flag.isLocked) != 0
                    ))
                }
                results.append((key, assets, BucketData.group(assets), hashes))
            }
            return results
        }
    }
}
