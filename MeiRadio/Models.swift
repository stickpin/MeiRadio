import SwiftUI

/// One radio brand, defined by its config.json URL.
struct RadioSource: Identifiable, Hashable {
    let id: String
    let name: String
    let configURL: URL
    let color: Color

    static let all: [RadioSource] = [
        RadioSource(id: "nrj-nostalgie-de",
                    name: "Nostalgie",
                    configURL: URL(string: "https://api.nrjnet.de/webradio/nrj-nostalgie-de/config.json")!,
                    color: Color(red: 0.18, green: 0.44, blue: 0.89)),
        RadioSource(id: "nrj-energy-de",
                    name: "Energy",
                    configURL: URL(string: "https://api.nrjnet.de/webradio/nrj-energy-de/config_national.json")!,
                    color: Color(red: 0.89, green: 0.15, blue: 0.18)),
    ]

    static func with(id: String) -> RadioSource {
        all.first { $0.id == id } ?? all[0]
    }
}

/// One stream inside a config's "channels" object.
struct Channel: Identifiable, Hashable {
    let id: String            // "<source id>/<channel id>", stable across launches
    let channelID: String
    let sourceID: String
    let title: String
    let detail: String?
    let streamURL: URL        // the "mp3" field (actually serves AAC)
    let currentURL: URL?
    let playlistURL: URL?
    let coverURL: URL?        // streamCover, small
    let largeCoverURL: URL?   // streamCover, large
    let isDefault: Bool

    var source: RadioSource { RadioSource.with(id: sourceID) }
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
