import SwiftUI

/// One radio brand. Each brand has its own source adapter (see `API`), which maps its data to
/// the same `Channel` and `Song` models.
struct RadioSource: Identifiable, Hashable {
    enum Kind: Hashable {
        /// NRJ's web radio API: every channel is listed in one config.json.
        case nrj(configURL: URL)
        /// Radio BOB!: the station list is built from the website (see `BobSource`).
        case bob
    }

    let id: String
    let name: String
    let kind: Kind
    let color: Color
    /// The station's website, linked from the About window.
    let website: URL

    static let all: [RadioSource] = [
        RadioSource(id: "nrj-nostalgie-de",
                    name: "Nostalgie",
                    kind: .nrj(configURL: URL(string: "https://api.nrjnet.de/webradio/nrj-nostalgie-de/config.json")!),
                    color: Color(red: 0.18, green: 0.44, blue: 0.89),
                    website: URL(string: "https://nostalgie-radio.de")!),
        RadioSource(id: "nrj-energy-de",
                    name: "Energy",
                    kind: .nrj(configURL: URL(string: "https://api.nrjnet.de/webradio/nrj-energy-de/config_national.json")!),
                    color: Color(red: 0.89, green: 0.15, blue: 0.18),
                    website: URL(string: "https://www.energy.de")!),
        RadioSource(id: "radio-bob",
                    name: "Radio BOB",
                    kind: .bob,
                    color: Color(red: 0.96, green: 0.62, blue: 0.10),
                    website: URL(string: "https://www.radiobob.de")!),
    ]

    static func with(id: String) -> RadioSource {
        all.first { $0.id == id } ?? all[0]
    }

    var isNRJ: Bool {
        if case .nrj = kind { return true }
        return false
    }
}

/// A group of channels inside a radio's section, like the groups on radiobob.de.
enum ChannelGroup: String, Codable, CaseIterable, Hashable {
    case live, decades, genres, artists

    var title: String {
        switch self {
        case .live: String(localized: "Live", comment: "Sidebar group of a radio's live streams")
        case .decades: String(localized: "Decades", comment: "Sidebar group of decade streams (70s, 80s…)")
        case .genres: String(localized: "Genres", comment: "Sidebar group of genre streams")
        case .artists: String(localized: "Artists", comment: "Sidebar group of artist streams")
        }
    }

    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// One stream of a radio.
struct Channel: Identifiable, Hashable {
    let id: String            // "<source id>/<channel id>", stable across launches
    let channelID: String
    let sourceID: String
    let title: String
    let detail: String?
    let streamURL: URL
    /// NRJ: the current song and playlist URLs from the config.
    let currentURL: URL?
    let playlistURL: URL?
    /// Radio BOB: the station id of the song data ("Iris") server.
    var irisStation: String? = nil
    let coverURL: URL?        // station icon, small
    let largeCoverURL: URL?   // station icon, large
    let isDefault: Bool
    /// The group in the sidebar, for radios that group their channels.
    var group: ChannelGroup? = nil
    /// Sort position inside the group before the name (lower first).
    var rank = 0

    var source: RadioSource { RadioSource.with(id: sourceID) }

    /// Whether there is song data for the now-playing header.
    var hasSongData: Bool { currentURL != nil || irisStation != nil }
    /// Whether there is a playlist of the last hour.
    var hasPlaylist: Bool { playlistURL != nil || irisStation != nil }
}

struct Song: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let start: Date?
    let end: Date?
    let artURL: URL?
    let appleMusicURL: URL?
    /// The "Advertisement" placeholder shown while the stream plays an ad.
    var isAd = false
}
