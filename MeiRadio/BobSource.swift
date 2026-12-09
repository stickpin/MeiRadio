import Foundation
import OSLog

private let bobLog = Logger(subsystem: "MeiRadio", category: "bob")

/// Radio BOB!: the stations come from the website (see `BobCatalog`), the songs from the
/// "Iris" song data server the website's player and playlist page use.
enum BobSource {
    private static let iris = "https://iris-bob.loverad.io"

    // MARK: Channels

    /// The stored station list (downloaded earlier, or the copy inside the app), or the
    /// website's list if there is none.
    static func channels(for source: RadioSource) async throws -> [Channel] {
        if let stations = await BobCatalog.shared.stored() { return channels(from: stations, source: source) }
        return channels(from: try await BobCatalog.shared.refresh(force: true), source: source)
    }

    static func channels(from stations: [BobStation], source: RadioSource) -> [Channel] {
        stations.map { station in
            Channel(id: "\(source.id)/\(station.id)",
                    channelID: station.id,
                    sourceID: source.id,
                    title: station.title,
                    detail: station.detail,
                    streamURL: station.stream,
                    currentURL: nil,
                    playlistURL: nil,
                    irisStation: station.station,
                    coverURL: station.logo.flatMap { sized($0, 120) },
                    largeCoverURL: station.logo,
                    isDefault: station.id == "bob-national",
                    group: station.group,
                    rank: station.rank)
        }
    }

    /// The logo server scales on request; the plain URL is the full 512 px image.
    private static func sized(_ url: URL, _ pixels: Int) -> URL? {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.queryItems = [URLQueryItem(name: "width", value: "\(pixels)"),
                             URLQueryItem(name: "height", value: "\(pixels)")]
        return parts?.url ?? url
    }

    // MARK: Songs

    /// The song on air now; check again when it ends.
    static func current(station: String) async throws -> (song: Song?, nextUpdate: Date?) {
        var parts = URLComponents(string: "\(iris)/flow.json")!
        parts.queryItems = [URLQueryItem(name: "station", value: station)]
        let songs = songs(in: try await API.json(from: parts.url!, live: true))
        // The answer can hold the song twice; take the newest one that has started.
        let now = Date.now.addingTimeInterval(60)
        let song = songs.filter { ($0.start ?? .distantPast) <= now }
            .max { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
        return (song, song?.end)
    }

    /// Songs played in the last hour, oldest first.
    static func history(station: String) async throws -> [Song] {
        let now = Date.now
        // The server reads the times as German local time whatever offset they carry, so
        // send them in German time like the website does (UTC would give the hour before).
        let start = berlinFormatter.string(from: now.addingTimeInterval(-3600))
        let end = berlinFormatter.string(from: now.addingTimeInterval(60))
        var parts = URLComponents(string: "\(iris)/search.json")!
        parts.queryItems = [URLQueryItem(name: "station", value: station),
                            URLQueryItem(name: "start", value: start),
                            URLQueryItem(name: "end", value: end)]
        // URLComponents leaves "+" alone in a query, and the server would read it as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return API.tidyHistory(songs(in: try await API.json(from: parts.url!, live: true)))
    }

    private static let berlinFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Berlin")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx"
        return formatter
    }()

    /// The songs of a flow.json or search.json answer:
    /// result.entry[] { airtime, duration, song.entry[0] { title, artist.entry[].name, … } }.
    private static func songs(in json: Any) -> [Song] {
        let entries = ((json as? [String: Any])?["result"] as? [String: Any])?["entry"] as? [[String: Any]] ?? []
        return entries.compactMap { entry -> Song? in
            guard let song = (entry["song"] as? [String: Any]).flatMap(firstEntry),
                  let rawTitle = song["title"] as? String else { return nil }
            let title = NameCase.title(API.clean(rawTitle))
            guard !title.isEmpty else { return nil }
            let names = ((song["artist"] as? [String: Any])?["entry"] as? [[String: Any]] ?? [])
                .compactMap { ($0["name"] as? String).map(API.clean) }
                .filter { !$0.isEmpty }
            let artist = NameCase.artist(names.joined(separator: ", "))
            let airtime = entry["airtime"] as? String
            let start = API.date(airtime)
            let duration = number(entry["duration"])
            let end = duration.flatMap { duration in start?.addingTimeInterval(duration) }
            let art = ["cover_art_url_xl", "cover_art_url_l", "cover_art_url_custom", "cover_art_url_xxl"].lazy
                .compactMap { (song[$0] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) } }
                .first
            let apple = (song["affiliate_url"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
            return Song(id: API.songID(artist: artist, title: title, start: airtime),
                        title: title, artist: artist, start: start, end: end,
                        artURL: art, appleMusicURL: apple)
        }
    }

    private static func firstEntry(_ object: [String: Any]) -> [String: Any]? {
        (object["entry"] as? [[String: Any]])?.first
    }

    private static func number(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }
}

/// One Radio BOB! stream, as stored in the station list.
struct BobStation: Codable, Hashable {
    /// The stream's name on the stream server (e.g. "bob-alternative"): stable, so favorites
    /// survive a refreshed list.
    let id: String
    /// The Iris station id for the song data.
    let station: String
    let title: String
    let group: ChannelGroup
    var rank = 0
    let stream: URL
    let logo: URL?
    let detail: String?
}

/// The Radio BOB! station list. Building it takes about 60 small requests, so it is built
/// rarely: kept on disk, refreshed in the background at most weekly (or when a stream fails),
/// with a copy inside the app for the first launch.
actor BobCatalog {
    static let shared = BobCatalog()

    private static let maxAge: TimeInterval = 7 * 24 * 3600
    /// Refreshing because a stream failed happens at most this often.
    private static let failureRefreshInterval: TimeInterval = 3600

    private struct StoredList: Codable {
        let updated: Date
        let stations: [BobStation]
    }

    private var running: Task<[BobStation], Error>?
    private var lastAttempt: Date?

    private static var cacheURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MeiRadio", isDirectory: true)
            .appendingPathComponent("BobStations.json")
    }

    private static func read(_ url: URL?) -> StoredList? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let list = try? decoder.decode(StoredList.self, from: data), !list.stations.isEmpty else { return nil }
        return list
    }

    /// The newer of the downloaded list and the app's own copy.
    private func newest() -> StoredList? {
        let cached = Self.read(Self.cacheURL)
        let bundled = Self.read(Bundle.main.url(forResource: "BobStations", withExtension: "json"))
        switch (cached, bundled) {
        case let (c?, b?): return c.updated >= b.updated ? c : b
        default: return cached ?? bundled
        }
    }

    func stored() -> [BobStation]? { newest()?.stations }

    var isDue: Bool {
        guard let list = newest() else { return true }
        return Date.now.timeIntervalSince(list.updated) > Self.maxAge
    }

    /// Builds the list again and stores it. Without `force`, throws instead if a refresh was
    /// tried within the last hour.
    @discardableResult
    func refresh(force: Bool) async throws -> [BobStation] {
        if let running { return try await running.value }
        if !force, let lastAttempt, Date.now.timeIntervalSince(lastAttempt) < Self.failureRefreshInterval {
            throw CancellationError()
        }
        lastAttempt = .now
        let task = Task { try await Self.build() }
        running = task
        defer { running = nil }
        let stations = try await task.value
        save(stations)
        return stations
    }

    private func save(_ stations: [BobStation]) {
        guard let url = Self.cacheURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(StoredList(updated: .now, stations: stations)).write(to: url, options: .atomic)
        } catch {
            bobLog.error("saving the station list failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Building

    private static let site = "https://www.radiobob.de"

    /// One entry of the website player's stream list.
    private struct PlayerStream {
        let station: String
        let name: String
        let stream: URL
        let id: String
        let logo: URL?
        /// A copy of another stream for the Wacken Radio player.
        let isCopy: Bool
    }

    /// What a stream's own page says about it.
    private struct StreamPage {
        let station: String?
        let stream: URL
        let id: String
        let title: String?
        let detail: String?
        let image: URL?
    }

    /// The list from the website: the player's stream list (every stream with its logo) and
    /// the streams page, whose groups (decades, genres, artists) point to each stream's page.
    private static func build() async throws -> [BobStation] {
        async let playerJSON = API.json(from: URL(string: "\(site)/streams/api")!)
        async let pageJSON = API.json(from: URL(string: "\(site)/api/musik/streams")!)
        let player = playerStreams(try await playerJSON)
        let groups = teaserGroups(try await pageJSON)
        let aliases = groups.flatMap { group in group.aliases.map { (group: group.group, alias: $0) } }
        let pages = await streamPages(aliases.map(\.alias))

        // The first entry per stream, skipping the Wacken Radio player's copies.
        var playerByID: [String: PlayerStream] = [:]
        for entry in player.sorted(by: { !$0.isCopy && $1.isCopy }) where playerByID[entry.id] == nil {
            playerByID[entry.id] = entry
        }

        var used = Set<String>()
        var stations: [BobStation] = []
        for entry in player where entry.name.hasPrefix("Livestream") && !entry.isCopy {
            guard used.insert(entry.id).inserted else { continue }
            stations.append(BobStation(id: entry.id, station: entry.station, title: entry.name, group: .live,
                                       rank: entry.id == "bob-national" ? 0 : 1,
                                       stream: entry.stream, logo: entry.logo, detail: nil))
        }
        for (group, alias) in aliases {
            guard let page = pages[alias], used.insert(page.id).inserted else { continue }
            let known = playerByID[page.id]
            guard let station = page.station ?? known?.station else { continue }
            stations.append(BobStation(id: page.id, station: station,
                                       title: known?.name ?? cleanTitle(page.title ?? page.id),
                                       group: group, stream: page.stream,
                                       logo: known?.logo ?? page.image, detail: page.detail))
        }
        // Streams the groups don't list (or whose page didn't load) go with the genres.
        for entry in player where !entry.isCopy || playerByID[entry.id]?.station == entry.station {
            guard used.insert(entry.id).inserted else { continue }
            stations.append(BobStation(id: entry.id, station: entry.station, title: entry.name,
                                       group: entry.name.hasPrefix("Livestream") ? .live : .genres,
                                       stream: entry.stream, logo: entry.logo, detail: nil))
        }
        guard stations.count >= 10 else { throw URLError(.cannotParseResponse) }
        bobLog.info("station list: \(stations.count) streams")
        return stations
    }

    private static func playerStreams(_ json: Any) -> [PlayerStream] {
        // An object keyed "1", "2", …: keep the website's order.
        let entries: [Any]
        if let dict = json as? [String: Any] {
            entries = dict.sorted { (Int($0.key) ?? .max, $0.key) < (Int($1.key) ?? .max, $1.key) }.map(\.value)
        } else {
            entries = json as? [Any] ?? []
        }
        return entries.compactMap { item -> PlayerStream? in
            guard let item = item as? [String: Any],
                  let station = string(item["station_id"]),
                  let name = (item["stream"] as? String).map(API.clean), !name.isEmpty,
                  let raw = item["url_high"] as? String,
                  let (stream, id) = streamURL(raw) else { return nil }
            return PlayerStream(station: station, name: name, stream: stream, id: id,
                                logo: (item["stream_logo"] as? String).flatMap(withoutQuery),
                                isCopy: raw.contains("homepage_"))
        }
    }

    /// The stream URLs of the website's player end in a tracking folder ("…/mp3-192/homepage/");
    /// the plain stream is the part before it. Only Radio BOB!'s own stream server counts.
    private static func streamURL(_ raw: String) -> (URL, String)? {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("//") { text = "https:" + text }
        if text.hasPrefix("http://") { text = "https://" + text.dropFirst("http://".count) }
        guard let url = URL(string: text), let host = url.host, host.hasSuffix("radiobob.de") else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let id = parts.first else { return nil }
        let kept = parts.prefix { !$0.hasPrefix("homepage") }
        guard let clean = URL(string: "https://\(host)/\(kept.joined(separator: "/"))/") else { return nil }
        return (clean, id)
    }

    private static func withoutQuery(_ text: String) -> URL? {
        guard var parts = URLComponents(string: text) else { return nil }
        parts.query = nil
        return parts.url
    }

    /// The teaser sections of the streams page, in order: decades, genres, artists.
    private static func teaserGroups(_ json: Any) -> [(group: ChannelGroup, aliases: [String])] {
        let sections = (json as? [String: Any])?["sections"] as? [[String: Any]] ?? []
        let teasers = sections.filter { $0["type"] as? String == "teaser" }
        return teasers.enumerated().map { index, section in
            let title = (section["title"] as? String ?? "").lowercased()
            let group: ChannelGroup
            if title.contains("jahrzehnt") || title.contains("dekade") { group = .decades }
            else if title.contains("artist") || title.contains("künstler") { group = .artists }
            else if title.contains("genre") { group = .genres }
            else { group = [.decades, .genres, .artists][min(index, 2)] }
            let aliases = (section["teasers"] as? [[String: Any]] ?? []).compactMap { teaser -> String? in
                let path = (teaser["path"] as? [String: Any])?["alias"] as? String
                    ?? ((teaser["intro"] as? [String: Any])?["link"] as? [String: Any])?["uri"] as? String
                return path.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) }
                    .flatMap { $0.isEmpty ? nil : $0 }
            }
            return (group, aliases)
        }
    }

    /// Each stream's page, four at a time. Pages that fail are left out.
    private static func streamPages(_ aliases: [String]) async -> [String: StreamPage] {
        await withTaskGroup(of: (String, StreamPage?).self, returning: [String: StreamPage].self) { group in
            var pending = aliases[...]
            func add() {
                guard let alias = pending.popFirst() else { return }
                group.addTask {
                    guard let encoded = alias.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                          let url = URL(string: "\(site)/api/\(encoded)"),
                          let json = try? await API.json(from: url) else { return (alias, nil) }
                    return (alias, streamPage(json))
                }
            }
            for _ in 0..<4 { add() }
            var pages: [String: StreamPage] = [:]
            while let (alias, page) = await group.next() {
                if let page { pages[alias] = page }
                add()
            }
            return pages
        }
    }

    private static func streamPage(_ json: Any) -> StreamPage? {
        guard let page = json as? [String: Any] else { return nil }
        let sections = page["sections"] as? [[String: Any]] ?? []
        guard let channel = sections.lazy.compactMap({ $0["audiotheque_channel"] as? [String: Any] }).first,
              let raw = (channel["audiotheque_channel_urls"] as? [String: Any])?["high"] as? String,
              let (stream, id) = streamURL(raw) else { return nil }
        let station = string((channel["audiotheque_channel_iris"] as? [String: Any])?["station_id"])
        let intro = page["intro"] as? [String: Any]
        let title = (intro?["title"] as? String ?? page["title"] as? String).map(API.clean)
        let detail = ((intro?["text"] as? [String: Any])?["value"] as? String).map(plainText)
            .flatMap { $0.isEmpty ? nil : $0 }
        let derivatives = ((((intro?["image"] as? [String: Any])?["image"] as? [String: Any])?["meta"]
            as? [String: Any])?["derivatives"] as? [String: Any])
        let image = (derivatives?["1_1"] as? String).flatMap(URL.init(string:))
        return StreamPage(station: station, stream: stream, id: id, title: title, detail: detail, image: image)
    }

    /// "BOBs Alternative Rock-Stream " → "Alternative Rock".
    private static func cleanTitle(_ text: String) -> String {
        var title = API.clean(text)
        for prefix in ["BOBs ", "BOB's ", "BOB’s "] where title.hasPrefix(prefix) {
            title = String(title.dropFirst(prefix.count))
        }
        for suffix in ["-Stream", " Stream", "-Collection"] where title.hasSuffix(suffix) {
            title = String(title.dropLast(suffix.count))
        }
        return title.trimmingCharacters(in: .whitespaces)
    }

    private static func plainText(_ html: String) -> String {
        let stripped = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
        return stripped.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func string(_ value: Any?) -> String? {
        if let s = value as? String, !s.isEmpty { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }
}
