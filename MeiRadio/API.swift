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

    /// Untyped JSON, for pages whose shape is too loose for Decodable.
    static func json(from url: URL, live: Bool = false) async throws -> Any {
        let (data, response) = try await (live ? liveSession : session).data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return try JSONSerialization.jsonObject(with: data)
    }

    // MARK: Source adapters

    /// The channels of one radio.
    static func channels(for source: RadioSource) async throws -> [Channel] {
        switch source.kind {
        case .nrj(let configURL): return try await NRJSource.channels(for: source, configURL: configURL)
        case .bob: return try await BobSource.channels(for: source)
        }
    }

    /// The song on air now, plus the time to check again.
    static func current(for channel: Channel) async throws -> (song: Song?, nextUpdate: Date?) {
        if let station = channel.irisStation { return try await BobSource.current(station: station) }
        guard let url = channel.currentURL else { return (nil, nil) }
        return try await NRJSource.current(from: url)
    }

    /// Songs played in roughly the last hour, oldest first.
    static func history(for channel: Channel) async throws -> [Song] {
        if let station = channel.irisStation { return try await BobSource.history(station: station) }
        guard let url = channel.playlistURL else { return [] }
        return try await NRJSource.history(from: url)
    }

    /// Sorts songs oldest first, drops a song that repeats the one just before it and makes
    /// the ids unique (list rows need that; the APIs can repeat a song with the same start).
    static func tidyHistory(_ songs: [Song]) -> [Song] {
        let byStart = songs.sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
        var kept: [Song] = []
        for song in byStart {
            if let previous = kept.last,
               previous.title.caseInsensitiveCompare(song.title) == .orderedSame,
               previous.artist.caseInsensitiveCompare(song.artist) == .orderedSame { continue }
            kept.append(song)
        }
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

    static func pickImage(_ images: [String: String]?, preferring keys: [String]) -> URL? {
        guard let images, !images.isEmpty else { return nil }
        let value = keys.lazy.compactMap { images[$0] }.first ?? images.values.first
        return value.flatMap(URL.init(string:))
    }
}

// MARK: - Lenient decoding
// The station APIs send empty objects as [], numbers as strings and leave fields out, so
// everything optional is decoded leniently.

extension KeyedDecodingContainer {
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        do { return try decodeIfPresent(T.self, forKey: key) } catch { return nil }
    }
}

/// Decodes a value but turns a failure into nil, so one bad entry doesn't drop the whole list.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
