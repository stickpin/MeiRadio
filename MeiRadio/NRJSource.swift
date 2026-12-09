import Foundation

/// The NRJ web radio API (Nostalgie and Energy): a config.json per radio lists every channel
/// with its stream, current-song and playlist URLs.
enum NRJSource {
    static func channels(for source: RadioSource, configURL: URL) async throws -> [Channel] {
        let config = try await API.fetch(ConfigDTO.self, from: configURL)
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
                coverURL: API.pickImage(dto.streamCover, preferring: ["200x200", "500x500", "600x600"]),
                largeCoverURL: API.pickImage(dto.streamCover, preferring: ["600x600", "1000x1000", "500x500"]),
                isDefault: channelID == config.defaultChannel
            )
        }
    }

    /// The song on air now, plus the time the API says to check again.
    static func current(from url: URL) async throws -> (song: Song?, nextUpdate: Date?) {
        let dto = try await API.fetch(CurrentDTO.self, from: url, live: true)
        let title = NameCase.title(API.clean(dto.mediaItem?.title ?? dto.title ?? ""))
        let artist = NameCase.artist(API.clean(dto.mediaItem?.artist ?? dto.artist ?? ""))
        let next = API.date(dto.nextUpdate)
        guard !title.isEmpty else { return (nil, next) }
        let art = dto.mediaItem?.artUri.flatMap(URL.init(string:))
            ?? API.pickImage(dto.images, preferring: ["600x600", "500x500", "200x200"])
        let song = Song(id: API.songID(artist: artist, title: title, start: dto.start),
                        title: title, artist: artist,
                        start: API.date(dto.start), end: API.date(dto.end),
                        artURL: art,
                        appleMusicURL: dto.appleTrackViewUrl.flatMap(URL.init(string:)))
        return (song, next)
    }

    /// Songs played in roughly the last hour, oldest first.
    static func history(from url: URL) async throws -> [Song] {
        let dto = try await API.fetch(PlaylistDTO.self, from: url, live: true)
        let songs = (dto.playlist?.songs ?? []).compactMap { item -> Song? in
            guard let s = item.value, let rawTitle = s.title else { return nil }
            let title = NameCase.title(API.clean(rawTitle))
            guard !title.isEmpty else { return nil }
            let artist = NameCase.artist(API.clean(s.artist ?? ""))
            return Song(id: API.songID(artist: artist, title: title, start: s.start),
                        title: title, artist: artist,
                        start: API.date(s.start), end: API.date(s.end),
                        artURL: API.pickImage(s.images, preferring: ["200x200", "100x100", "500x500"]),
                        appleMusicURL: s.appleTrackViewUrl.flatMap(URL.init(string:)))
        }
        return API.tidyHistory(songs)
    }
}

// MARK: - JSON shapes
// The API is PHP-generated: empty objects sometimes arrive as [] and fields can be missing,
// so everything optional is decoded leniently.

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
