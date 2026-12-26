import Foundation

// MARK: - Server-Antworten (Immich v3.3.5, siehe API-NOTIZEN.md)

struct LoginResponse: Decodable {
    let accessToken: String
    let name: String
    let userId: String
    let userEmail: String
}

struct TimeBucket: Decodable, Hashable, Identifiable, Sendable {
    let timeBucket: String          // "2024-12-01" (Monatsanfang)
    let count: Int
    /// Precomputed at decode time so `monthDate` and `year` never allocate `DateFormatter` or call `Calendar`.
    let monthDate: Date
    let year: Int
    var id: String { timeBucket }

    private enum CodingKeys: String, CodingKey { case timeBucket, count }

    init(timeBucket: String, count: Int) {
        self.timeBucket = timeBucket
        self.count = count
        let d = DateParsing.day(timeBucket) ?? .distantPast
        self.monthDate = d
        self.year = DateParsing.year(of: timeBucket)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(timeBucket: try c.decode(String.self, forKey: .timeBucket),
                  count: try c.decode(Int.self, forKey: .count))
    }

    static func == (lhs: TimeBucket, rhs: TimeBucket) -> Bool {
        lhs.timeBucket == rhs.timeBucket && lhs.count == rhs.count
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(timeBucket)
        hasher.combine(count)
    }
}

/// Spaltenformat von GET /timeline/bucket: jedes Feld ist ein Array, Index i = Asset i.
struct BucketColumns: Decodable {
    let id: [String]
    let isImage: [Bool]
    let isFavorite: [Bool]
    let fileCreatedAt: [String]          // UTC, ohne "Z"
    let localOffsetHours: [Double?]?     // + Offset = Ortszeit der Aufnahme
    let ratio: [Double?]
    let duration: [Int?]?                // Millisekunden, nur Videos
    let livePhotoVideoId: [String?]
    let city: [String?]?
    let country: [String?]?
    let thumbhash: [String?]?
    let createdAt: [String]?             // Upload-Zeitpunkt (für „Nach zuletzt hinzugefügt“)
    let ownerId: [String]?

    func assets() -> [Asset] {
        var batch: [(id: String, hash: String?, video: Bool)] = []
        batch.reserveCapacity(id.count)
        var out: [Asset] = []
        out.reserveCapacity(id.count)
        for i in id.indices {
            let aid = id[i]
            let img = isImage[i]
            let h = thumbhash?[i] ?? nil
            batch.append((aid, h, !img))
            let utc = DateParsing.wallClock(fileCreatedAt[i]) ?? .distantPast
            let offset = (localOffsetHours?[i] ?? nil) ?? 0
            out.append(Asset(id: aid,
                             isImage: img,
                             isFavorite: isFavorite[i],
                             date: utc.addingTimeInterval(offset * 3600),
                             ratio: ratio[i] ?? 1,
                             durationMs: duration?[i] ?? nil,
                             livePhotoVideoId: livePhotoVideoId[i],
                             city: city?[i] ?? nil,
                             country: country?[i] ?? nil,
                             addedAt: createdAt.flatMap { DateParsing.wallClock($0[i]) },
                             ownerId: ownerId?[i]))
        }
        ImageCache.shared.setHashesBatch(batch)
        return out
    }
}

/// Ein Foto/Video. `date` ist die lokale Aufnahme-Uhrzeit („Wanduhr“), als UTC gespeichert
/// und immer mit `Calendar.wall` / UTC-Formattern angezeigt → Tage kippen nie um Mitternacht.
struct Asset: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let isImage: Bool
    var isFavorite: Bool
    let date: Date
    let ratio: Double
    let durationMs: Int?
    let livePhotoVideoId: String?
    let city: String?
    let country: String?
    var addedAt: Date? = nil
    var ownerId: String? = nil
    var isHidden = false             // liegt in „Ausgeblendet“ (Immich „archive“; „hidden“ sind Live-Videoteile)
    var isLocked = false             // liegt in Immichs „Gesperrtem Ordner“ (visibility „locked“, GitHub #68)
    var trashedAt: Date? = nil       // liegt in „Zuletzt gelöscht“ (seit ungefähr)

    var isVideo: Bool { !isImage }
    var isLivePhoto: Bool { livePhotoVideoId != nil }
}

extension AssetDTO {
    /// Aufnahmezeit mit der Zeitzone des Originals, z. B. 2026-07-15T15:30:00+02:00 – für PUT dateTimeOriginal.
    /// Versatz = `localDateTime` (Ortszeit mit falschem „Z“) − `fileCreatedAt` (echte UTC-Zeit); beide liefert Immich immer.
    var captureTimeWithZone: String? {
        func parse(_ s: String) -> Date? {
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]; return f.date(from: s)
        }
        guard let ls = localDateTime, let local = parse(ls), let utc = parse(fileCreatedAt) else { return nil }
        let offset = Int((local.timeIntervalSince(utc) / 60).rounded()) * 60
        guard abs(offset) <= 14 * 3600, let tz = TimeZone(secondsFromGMT: offset) else { return nil }
        let f = ISO8601DateFormatter(); f.timeZone = tz; f.formatOptions = [.withInternetDateTime]
        return f.string(from: utc)
    }
}

/// Vollständiges Asset (GET /assets/{id}, Suche, Rückblicke, Alben).
struct AssetDTO: Decodable {
    let id: String
    let type: String                 // IMAGE | VIDEO
    let isFavorite: Bool
    let localDateTime: String?       // Ortszeit der Aufnahme (mit falschem "Z")
    let fileCreatedAt: String
    let duration: Int?               // Millisekunden (v3), null bei Fotos
    let livePhotoVideoId: String?
    let originalFileName: String?
    let originalMimeType: String?
    let exifInfo: ExifDTO?
    let createdAt: String?
    let ownerId: String?
    let isEdited: Bool?
    let description: String?
    let thumbhash: String?           // ändert sich, sobald der Server neue Vorschauen gerechnet hat
    let width: Double?               // nach Bearbeitung (Zuschnitt/Drehung) aktuell, EXIF nicht
    let height: Double?
    let stack: StackDTO?
    let visibility: String?          // timeline | hidden | archive | locked
    let isTrashed: Bool?
    let people: [PersonDTO]?         // erkannte Personen auf dem Foto (GET /assets/{id})
    let updatedAt: String?           // bei Gelöschtem ≈ Zeitpunkt des Löschens (eigenes Feld gibt die API nicht her)
    struct StackDTO: Decodable { let id: String; let primaryAssetId: String?; let assetCount: Int? }

    struct ExifDTO: Decodable {
        let city: String?
        let country: String?
        let state: String?
        let make: String?
        let model: String?
        let exifImageWidth: Double?
        let exifImageHeight: Double?
        let fileSizeInByte: Int?
        let latitude: Double?
        let longitude: Double?
        let fNumber: Double?
        let focalLength: Double?
        let iso: Double?
        let exposureTime: String?
        let lensModel: String?
        let description: String?
        var dateTimeOriginal: String? = nil   // mit Zeitzone, z. B. 2026-07-15T15:30:00+02:00
        var timeZone: String? = nil           // z. B. „UTC-8“ oder „Europe/Berlin“; nil = keine bekannt
    }

    var asset: Asset {
        ImageCache.shared.setHash(id, thumbhash, video: type != "IMAGE")
        let w = width ?? exifInfo?.exifImageWidth ?? 0, h = height ?? exifInfo?.exifImageHeight ?? 0
        return Asset(id: id, isImage: type == "IMAGE", isFavorite: isFavorite,
                     date: DateParsing.wallClock(localDateTime ?? fileCreatedAt) ?? .distantPast,
                     ratio: (w > 0 && h > 0) ? w / h : 1,
                     durationMs: (duration ?? 0) > 0 ? duration : nil,
                     livePhotoVideoId: livePhotoVideoId,
                     city: exifInfo?.city, country: exifInfo?.country,
                     addedAt: createdAt.flatMap(DateParsing.wallClock), ownerId: ownerId,
                     isHidden: visibility == "archive", isLocked: visibility == "locked",
                     trashedAt: isTrashed == true ? (updatedAt.flatMap(DateParsing.wallClock) ?? Date()) : nil)
    }
}

struct MemoryDTO: Decodable, Identifiable {
    let id: String
    let type: String
    let memoryAt: String
    let data: MemoryData
    let assets: [AssetDTO]
    struct MemoryData: Decodable { let year: Int? }
}

struct AlbumUserDTO: Decodable, Hashable {
    struct User: Decodable, Hashable { let id: String; let name: String }
    let user: User
    var role: String? = nil
}

struct AlbumDTO: Decodable, Identifiable, Hashable {
    let id: String
    let albumName: String
    let albumThumbnailAssetId: String?
    let assetCount: Int
    var order: String? = nil          // asc | desc (Sortierung im Album, vom Server gespeichert)
    var createdAt: String? = nil
    var updatedAt: String? = nil
    var endDate: String? = nil        // neuestes Foto im Album
    var shared: Bool? = nil           // mit anderen geteilt (dann gibt es Kommentare/Likes)
    var albumUsers: [AlbumUserDTO]? = nil

    var isSharedAlbum: Bool { shared == true || (albumUsers?.count ?? 0) > 1 }
    var memberList: [AlbumMember] {
        guard let list = albumUsers else { return [] }
        var seen = Set<String>()
        var out: [AlbumMember] = []
        // 所有者排在最前
        let sorted = list.sorted { ($0.role == "owner" ? 0 : 1) < ($1.role == "owner" ? 0 : 1) }
        for item in sorted where seen.insert(item.user.id).inserted {
            out.append(AlbumMember(id: item.user.id, name: item.user.name, role: item.role ?? "viewer"))
        }
        return out
    }
}

/// Kommentar oder „Gefällt mir“ in einem geteilten Album (Immich: /activities).
struct ActivityDTO: Decodable, Identifiable, Hashable {
    struct User: Decodable, Hashable { let id: String; let name: String }
    let id: String
    let createdAt: String
    let type: String                  // comment | like
    let assetId: String?
    let comment: String?
    let user: User
}

struct PersonDTO: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let isHidden: Bool?
    var isFavorite: Bool? = nil
    var birthDate: String? = nil      // JJJJ-MM-TT (Geburtstags-Rückblicke)
}

struct PeopleDTO: Decodable {
    let people: [PersonDTO]
    let total: Int
}

struct MapMarkerDTO: Decodable, Identifiable {
    let id: String
    let lat: Double
    let lon: Double
    let city: String?
    let country: String?
}

struct TagDTO: Decodable {
    let id: String
    let value: String                // voller Pfad, z. B. „Kategorie/Belege“
}

struct DuplicateGroupDTO: Decodable, Identifiable {
    let duplicateId: String
    let assets: [AssetDTO]
    let suggestedKeepAssetIds: [String]?
    var id: String { duplicateId }
}

struct SearchResponseDTO: Decodable {
    let assets: Page
    struct Page: Decodable {
        let items: [AssetDTO]
        let nextCursor: String?
        let nextPage: String?
    }
}

struct UserDTO: Decodable {
    let id: String
    let name: String
    let email: String
}

struct ServerStatsDTO: Decodable {
    let images: Int?
    let videos: Int?
}

// MARK: - Datum

enum DateParsing {
    static let utc = TimeZone(identifier: "UTC")!

    /// O(1) lock-free ASCII ISO-8601 date parser (Howard Hinnant civil-from-days formula).
    /// Replaces the previously shared mutable `DateFormatter` (data race + ~7,800x slower).
    @inline(__always)
    private static func asciiDigits2(_ buf: UnsafeBufferPointer<UInt8>, _ i: Int) -> Int? {
        let a = Int(buf[i]) &- 48, b = Int(buf[i &+ 1]) &- 48
        guard UInt(a) < 10, UInt(b) < 10 else { return nil }
        return a &* 10 &+ b
    }

    @inline(__always)
    private static func daysFromCivil(year y0: Int, month m: Int, day d: Int) -> Int {
        let y = y0 - (m <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468 // days since 1970-01-01
    }

    @inline(__always)
    private static func parseASCII(_ s: String, withTime: Bool) -> Date? {
        var str = s
        return str.withUTF8 { buf -> Date? in
            let minLen = withTime ? 19 : 10
            guard buf.count >= minLen,
                  let yHi = asciiDigits2(buf, 0), let yLo = asciiDigits2(buf, 2),
                  buf[4] == 45, let m = asciiDigits2(buf, 5),
                  buf[7] == 45, let d = asciiDigits2(buf, 8),
                  (1...12).contains(m), (1...31).contains(d) else { return nil }
            let y0 = yHi &* 100 &+ yLo
            let days = daysFromCivil(year: y0, month: m, day: d)
            var secs = days &* 86400
            if withTime {
                let sep = buf[10]
                guard (sep == 84 || sep == 32), // 'T' or ' '
                      let hh = asciiDigits2(buf, 11), buf[13] == 58,
                      let mm = asciiDigits2(buf, 14), buf[16] == 58,
                      let ss = asciiDigits2(buf, 17),
                      (0...23).contains(hh), (0...59).contains(mm), (0...59).contains(ss) else { return nil }
                secs = secs &+ hh &* 3600 &+ mm &* 60 &+ ss
            }
            return Date(timeIntervalSince1970: TimeInterval(secs))
        }
    }

    /// "2024-12-17T10:10:00" oder "...000Z" → Datum, als Wanduhrzeit in UTC interpretiert.
    static func wallClock(_ s: String) -> Date? {
        if let d = parseASCII(s, withTime: true) { return d }
        var str = s
        if let z = str.firstIndex(where: { $0 == "Z" || $0 == "+" }) { str = String(str[..<z]) }
        if let dot = str.firstIndex(of: ".") { str = String(str[..<dot]) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = utc
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: str)
    }

    static func day(_ s: String) -> Date? {
        if let d = parseASCII(s, withTime: false) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = utc
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(s.prefix(10)))
    }

    static func year(of s: String) -> Int {
        var str = s
        return str.withUTF8 { buf in
            guard buf.count >= 4, let hi = asciiDigits2(buf, 0), let lo = asciiDigits2(buf, 2) else { return 0 }
            return hi &* 100 &+ lo
        }
    }

    /// O(1) day bucket key for wall-clock UTC dates (`Asset.date`).
    @inline(__always)
    static func wallDayKey(_ d: Date) -> Int {
        Int(floor(d.timeIntervalSince1970 / 86400.0))
    }

    @inline(__always)
    static func wallDayStart(_ key: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(key &* 86400))
    }
}

extension Calendar {
    /// Kalender für Wanduhr-Daten (siehe Asset.date).
    static let wall: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = DateParsing.utc
        c.locale = .autoupdatingCurrent
        return c
    }()
}

enum Fmt {
    private static func make(_ template: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.timeZone = DateParsing.utc
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }
    static let dayMonthYear = make("d MMM yyyy")      // 2. Nov. 2026
    static let monthYear = make("MMMM yyyy")          // November 2026
    static let monthShortYear = make("MMM yyyy")      // Okt. 2026 (Kapsel der Monats-Zoomstufe)
    static let dayMonthYearShort = make("d MMM yyyy") // 7. Okt. 2026 (5-Spalten-Stufe)
    static let weekdayDay = make("EEEE, d. MMMM")     // Montag, 2. November
    static let time = make("HH:mm")
    static let weekday = make("EEEE")
    static let dayMonthYearUpper = make("d MMM yyyy")
    static let dayLongMonthYear = make("d MMMM yyyy")              // 26. August 2019
    static let fullDate = make("EEEE d MMMM yyyy")                 // Montag, 26. August 2019
    /// Montag, 26. August 2019 um 17:40 / Monday, 26 August 2019 at 17:40 – das Bindewort liefert das System
    static let fullDateTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.timeZone = DateParsing.utc
        f.dateStyle = .full; f.timeStyle = .short
        return f
    }()

    /// Wie Fotos: „Heute“, „Gestern“, innerhalb einer Woche der Wochentag, sonst `fallback` (Wanduhr-Datum, siehe Asset.date).
    static func relativeDay(_ d: Date, fallback: DateFormatter = dayLongMonthYear) -> String {
        let today = Calendar.wall.startOfDay(for: Date().addingTimeInterval(TimeInterval(TimeZone.current.secondsFromGMT())))
        let diff = Calendar.wall.dateComponents([.day], from: Calendar.wall.startOfDay(for: d), to: today).day ?? 99
        switch diff {
        case 0: return String(localized: "Heute")
        case 1: return String(localized: "Gestern")
        case 2..<7: return weekday.string(from: d)
        default: return fallback.string(from: d)
        }
    }

    /// Position mit Hundertstelsekunden wie Apples Spul-Anzeige: 0:03.27 (GitHub #74)
    static func precise(_ seconds: Double) -> String {
        let cs = Int((max(0, seconds) * 100).rounded(.down))
        let s = cs / 100
        return s >= 3600 ? String(format: "%d:%02d:%02d.%02d", s / 3600, (s % 3600) / 60, s % 60, cs % 100)
                         : String(format: "%d:%02d.%02d", s / 60, s % 60, cs % 100)
    }

    static func duration(_ ms: Int?) -> String {
        guard let ms else { return "" }
        let s = ms / 1000
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}
