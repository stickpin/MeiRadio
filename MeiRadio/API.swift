import Foundation

enum API {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    /// For the current song and the playlist: a hard 10 s limit on the whole request, no local
    /// cache, and a no-cache header. current.json is served with "Cache-Control: max-age=3600,
    /// public", which would let any cache on the way hold an old song for an hour.
    private static let liveSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 10
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.httpAdditionalHeaders = ["Cache-Control": "no-cache", "Pragma": "no-cache"]
        return URLSession(configuration: config)
    }()

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func fetch<T: Decodable>(_ type: T.Type, from url: URL, live: Bool = false) async throws -> T {
        let (data, response) = try await (live ? liveSession : session).data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func channels(for source: RadioSource) async throws -> [Channel] {
        let config = try await fetch(ConfigDTO.self, from: source.configURL)
        return config.channels.compactMap { key, dto -> Channel? in
            guard let stream = dto.mp3.flatMap(URL.init(string:)) else { return nil }
            let channelID = dto.id ?? key
            return Channel(
                id: "\(source.id)/\(channelID)",
                channelID: channelID,
                sourceID: source.id,
                title: dto.title,
                detail: dto.description,
                streamURL: stream,
                currentURL: dto.currentUrl.flatMap(URL.init(string:)),
                playlistURL: dto.playlistUrl.flatMap(URL.init(string:)),
                coverURL: pickImage(dto.streamCover, preferring: ["200x200", "500x500", "600x600"]),
                largeCoverURL: pickImage(dto.streamCover, preferring: ["600x600", "1000x1000", "500x500"]),
                isDefault: channelID == config.defaultChannel
            )
        }
    }

    /// The song on air now, plus the time the API says to check again.
    static func current(from url: URL) async throws -> (song: Song?, nextUpdate: Date?) {
        let dto = try await fetch(CurrentDTO.self, from: url, live: true)
        let title = NameCase.title(clean(dto.mediaItem?.title ?? dto.title ?? ""))
        let artist = NameCase.artist(clean(dto.mediaItem?.artist ?? dto.artist ?? ""))
        let next = date(dto.nextUpdate)
        guard !title.isEmpty else { return (nil, next) }
        let art = dto.mediaItem?.artUri.flatMap(URL.init(string:))
            ?? pickImage(dto.images, preferring: ["600x600", "500x500", "200x200"])
        let song = Song(id: songID(artist: artist, title: title, start: dto.start),
                        title: title, artist: artist,
                        start: date(dto.start), end: date(dto.end),
                        artURL: art,
                        appleMusicURL: dto.appleTrackViewUrl.flatMap(URL.init(string:)))
        return (song, next)
    }

    /// Songs played in roughly the last hour, oldest first.
    static func history(from url: URL) async throws -> [Song] {
        let dto = try await fetch(PlaylistDTO.self, from: url, live: true)
        let songs = (dto.playlist?.songs ?? []).compactMap { item -> Song? in
            guard let s = item.value, let rawTitle = s.title else { return nil }
            let title = NameCase.title(clean(rawTitle))
            guard !title.isEmpty else { return nil }
            let artist = NameCase.artist(clean(s.artist ?? ""))
            return Song(id: songID(artist: artist, title: title, start: s.start),
                        title: title, artist: artist,
                        start: date(s.start), end: date(s.end),
                        artURL: pickImage(s.images, preferring: ["200x200", "100x100", "500x500"]),
                        appleMusicURL: s.appleTrackViewUrl.flatMap(URL.init(string:)))
        }
        // Drop a song that repeats the one played just before it (by start time).
        let byStart = songs.sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
        var kept: [Song] = []
        for song in byStart {
            if let previous = kept.last,
               previous.title.caseInsensitiveCompare(song.title) == .orderedSame,
               previous.artist.caseInsensitiveCompare(song.artist) == .orderedSame { continue }
            kept.append(song)
        }
        // List rows need unique ids; the API can repeat a song with the same start.
        var seen = Set<String>()
        return kept.enumerated().map { index, song in
            guard !seen.insert(song.id).inserted else {
                let id = "\(song.id)#\(index)"
                seen.insert(id)
                return Song(id: id, title: song.title, artist: song.artist,
                            start: song.start, end: song.end,
                            artURL: song.artURL, appleMusicURL: song.appleMusicURL)
            }
            return song
        }
    }

    /// Decodes stray URL encoding (e.g. "%26") and trims whitespace.
    static func clean(_ text: String) -> String {
        (text.removingPercentEncoding ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func songID(artist: String, title: String, start: String?) -> String {
        "\(artist.lowercased())|\(title.lowercased())|\(start ?? "")"
    }

    static func date(_ string: String?) -> Date? {
        guard let string else { return nil }
        return isoFormatter.date(from: string)
    }

    private static func pickImage(_ images: [String: String]?, preferring keys: [String]) -> URL? {
        guard let images, !images.isEmpty else { return nil }
        let value = keys.lazy.compactMap { images[$0] }.first ?? images.values.first
        return value.flatMap(URL.init(string:))
    }
}

// MARK: - JSON shapes
// The API is PHP-generated: empty objects sometimes arrive as [] and fields can be missing,
// so everything optional is decoded leniently.

private extension KeyedDecodingContainer {
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        do { return try decodeIfPresent(T.self, forKey: key) } catch { return nil }
    }
}

/// Decodes a value but turns a failure into nil, so one bad entry doesn't drop the whole list.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

struct ConfigDTO: Decodable {
    let defaultChannel: String?
    let channels: [String: ChannelDTO]

    enum CodingKeys: String, CodingKey { case defaultChannel, channels }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaultChannel = c.lenient(String.self, .defaultChannel)
        let raw = try c.decode([String: Lenient<ChannelDTO>].self, forKey: .channels)
        channels = raw.compactMapValues { $0.value }
    }
}

struct ChannelDTO: Decodable {
    let id: String?
    let title: String
    let description: String?
    let mp3: String?
    let currentUrl: String?
    let playlistUrl: String?
    let streamCover: [String: String]?

    enum CodingKeys: String, CodingKey { case id, title, description, mp3, currentUrl, playlistUrl, streamCover }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(String.self, .id)
        title = try c.decode(String.self, forKey: .title)
        description = c.lenient(String.self, .description)
        mp3 = c.lenient(String.self, .mp3)
        currentUrl = c.lenient(String.self, .currentUrl)
        playlistUrl = c.lenient(String.self, .playlistUrl)
        streamCover = c.lenient([String: String].self, .streamCover)
    }
}

struct MediaItemDTO: Decodable {
    let title: String?
    let artist: String?
    let artUri: String?

    enum CodingKeys: String, CodingKey { case title, artist, artUri }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = c.lenient(String.self, .title)
        artist = c.lenient(String.self, .artist)
        artUri = c.lenient(String.self, .artUri)
    }
}

struct CurrentDTO: Decodable {
    let artist: String?
    let title: String?
    let start: String?
    let end: String?
    let nextUpdate: String?
    let appleTrackViewUrl: String?
    let images: [String: String]?
    let mediaItem: MediaItemDTO?

    enum CodingKeys: String, CodingKey { case artist, title, start, end, nextUpdate, appleTrackViewUrl, images, mediaItem }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        artist = c.lenient(String.self, .artist)
        title = c.lenient(String.self, .title)
        start = c.lenient(String.self, .start)
        end = c.lenient(String.self, .end)
        nextUpdate = c.lenient(String.self, .nextUpdate)
        appleTrackViewUrl = c.lenient(String.self, .appleTrackViewUrl)
        images = c.lenient([String: String].self, .images)
        mediaItem = c.lenient(MediaItemDTO.self, .mediaItem)
    }
}

struct PlaylistDTO: Decodable {
    let playlist: Body?

    struct Body: Decodable {
        let songs: [Lenient<SongDTO>]
        enum CodingKeys: String, CodingKey { case songs }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            songs = c.lenient([Lenient<SongDTO>].self, .songs) ?? []
        }
    }

    enum CodingKeys: String, CodingKey { case playlist }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        playlist = c.lenient(Body.self, .playlist)
    }
}

struct SongDTO: Decodable {
    let artist: String?
    let title: String?
    let start: String?
    let end: String?
    let appleTrackViewUrl: String?
    let images: [String: String]?

    enum CodingKeys: String, CodingKey { case artist, title, start, end, appleTrackViewUrl, images }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        artist = c.lenient(String.self, .artist)
        title = c.lenient(String.self, .title)
        start = c.lenient(String.self, .start)
        end = c.lenient(String.self, .end)
        appleTrackViewUrl = c.lenient(String.self, .appleTrackViewUrl)
        images = c.lenient([String: String].self, .images)
    }
}
