import Combine
import SwiftUI

@MainActor
final class RadioStore: ObservableObject {
    @Published private(set) var channels: [Channel] = []
    @Published private(set) var loadError: String?
    @Published private(set) var isLoading = false
    @Published private(set) var selected: Channel?
    @Published private(set) var nowPlaying: Song?
    @Published private(set) var history: [Song] = []
    /// Bumped whenever `history` is replaced, so the list is rebuilt instead of animated.
    @Published private(set) var historyRevision = 0
    /// True from a station switch until its first history request finishes.
    @Published private(set) var historyLoading = false
    @Published var searchText = ""
    @Published var expandedSources: Set<String> = Set(RadioSource.all.map(\.id))
    @Published var notificationsDenied = false

    @Published var favorites: Set<String> {
        didSet { defaults.set(Array(favorites), forKey: Keys.favorites) }
    }

    @Published var notificationsEnabled: Bool {
        didSet {
            defaults.set(notificationsEnabled, forKey: Keys.notify)
            guard notificationsEnabled, !oldValue else { return }
            Task {
                if await !Notifier.requestAuthorization() {
                    notificationsEnabled = false
                    notificationsDenied = true
                }
            }
        }
    }

    let player = AudioPlayer()

    private let defaults = UserDefaults.standard
    private var pollTask: Task<Void, Never>?
    private var playingChanges: AnyCancellable?

    private enum Keys {
        static let favorites = "favorites"
        static let notify = "notificationsEnabled"
        static let lastChannel = "lastChannel"
    }

    init() {
        if let saved = defaults.array(forKey: Keys.favorites) as? [String] {
            favorites = Set(saved)
        } else {
            favorites = ["nrj-nostalgie-de/nostalgie", "nrj-energy-de/national"]
        }
        notificationsEnabled = defaults.bool(forKey: Keys.notify)

        // Poll the current song and history only while playing. This catches every way playback
        // starts or stops: the play button, the media keys and Control Center.
        playingChanges = player.$isPlaying
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] isPlaying in
                guard let self else { return }
                if isPlaying {
                    if let channel = self.selected { self.startPolling(channel) }
                } else {
                    self.stopPolling()
                    // Paused before the new station's playlist arrived: still fetch it once.
                    if self.historyLoading, let channel = self.selected {
                        self.pollTask = Task { [weak self] in await self?.loadHistory(channel) }
                    }
                }
            }
        player.onNext = { [weak self] in self?.step(1) }
        player.onPrevious = { [weak self] in self?.step(-1) }
    }

    // MARK: Lists

    var favoriteChannels: [Channel] {
        channels.filter { favorites.contains($0.id) && matchesSearch($0) }.sorted(by: Self.byName)
    }

    func channels(in source: RadioSource) -> [Channel] {
        channels.filter { $0.sourceID == source.id && matchesSearch($0) }.sorted(by: Self.byName)
    }

    func channelCount(in source: RadioSource) -> Int {
        channels.filter { $0.sourceID == source.id }.count
    }

    var isSelectedFavorite: Bool {
        selected.map { favorites.contains($0.id) } ?? false
    }

    /// The order the previous/next buttons walk through: favorites, then each radio's channels.
    private var playOrder: [Channel] {
        let favs = channels.filter { favorites.contains($0.id) }.sorted(by: Self.byName)
        let rest = RadioSource.all.flatMap { source in
            channels.filter { $0.sourceID == source.id && !favorites.contains($0.id) }.sorted(by: Self.byName)
        }
        return favs + rest
    }

    static func byName(_ a: Channel, _ b: Channel) -> Bool {
        switch a.title.localizedStandardCompare(b.title) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return a.sourceID < b.sourceID
        }
    }

    private func matchesSearch(_ channel: Channel) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return query.isEmpty
            || channel.title.localizedCaseInsensitiveContains(query)
            || channel.source.name.localizedCaseInsensitiveContains(query)
    }

    // MARK: Loading

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        loadError = nil

        // The group returns its results instead of appending to captured vars: in Release
        // builds the `for await` loop over the group never ran and the list stayed empty.
        let results = await withTaskGroup(of: SourceLoad.self, returning: [SourceLoad].self) { group in
            for source in RadioSource.all {
                group.addTask {
                    do { return SourceLoad(name: source.name, channels: try await API.channels(for: source), error: nil) }
                    catch { return SourceLoad(name: source.name, channels: [], error: error.localizedDescription) }
                }
            }
            var collected: [SourceLoad] = []
            while let next = await group.next() { collected.append(next) }
            return collected
        }
        let loaded = results.flatMap(\.channels)
        var errors = results.compactMap { r in r.error.map { "\(r.name): \($0)" } }
        if loaded.isEmpty && errors.isEmpty {
            errors.append("No stations were returned.")
        }

        channels = loaded
        isLoading = false
        // Load every station icon now, so expanding a section never shows placeholders.
        ImageCache.shared.prefetch(loaded.compactMap(\.coverURL))
        loadError = errors.isEmpty ? nil : errors.joined(separator: "\n")

        if selected == nil {
            let last = defaults.string(forKey: Keys.lastChannel)
            let start = channels.first { $0.id == last }
                ?? favoriteChannels.first
                ?? channels.first { $0.isDefault }
            if let start { select(start, autoplay: true) }
        }
    }

    // MARK: Playback

    func select(id: String?) {
        guard let id, let channel = channels.first(where: { $0.id == id }) else { return }
        select(channel)
    }

    func select(_ channel: Channel, autoplay: Bool = true) {
        if channel.id == selected?.id {
            if autoplay && !player.isPlaying { player.play(url: channel.streamURL) }
            return
        }
        selected = channel
        defaults.set(channel.id, forKey: Keys.lastChannel)
        nowPlaying = nil
        history = []
        historyLoading = channel.playlistURL != nil
        let wasPlaying = player.isPlaying
        if autoplay || wasPlaying { player.play(url: channel.streamURL) }
        player.updateNowPlaying(song: nil, channel: channel)
        if wasPlaying {
            // Still playing, so the isPlaying observer won't fire: restart polling for the new channel.
            startPolling(channel)
        } else if !player.isPlaying {
            // Paused: fetch the history once so the list is fresh, without polling.
            pollTask?.cancel()
            pollTask = Task { [weak self] in await self?.loadHistory(channel) }
        }
        // Otherwise playback just started and the isPlaying observer started polling.
    }

    /// A click on a station row: switch to it, or resume it if it is the paused selected station.
    /// Does nothing to the station already playing. A click that also changes the list selection
    /// calls both this and `select(id:)`; whichever runs second finds it playing and does nothing.
    func activate(_ channel: Channel) {
        select(channel, autoplay: true)
    }

    func togglePlay() {
        guard let channel = selected else { return }
        if player.isPlaying { player.pause() } else { player.play(url: channel.streamURL) }
    }

    func step(_ delta: Int) {
        let order = playOrder
        guard !order.isEmpty else { return }
        let index = order.firstIndex { $0.id == selected?.id } ?? (delta > 0 ? -1 : 0)
        let next = ((index + delta) % order.count + order.count) % order.count
        select(order[next])
    }

    func toggleFavorite(_ channel: Channel) {
        if favorites.contains(channel.id) { favorites.remove(channel.id) } else { favorites.insert(channel.id) }
    }

    // MARK: Now playing

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func startPolling(_ channel: Channel) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var isFirst = true
            while !Task.isCancelled {
                guard let self else { return }
                let delay = await self.refresh(channel, announce: !isFirst)
                isFirst = false
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    /// Fetches the current song and returns how many seconds to wait before checking again.
    private func refresh(_ channel: Channel, announce: Bool) async -> TimeInterval {
        guard let url = channel.currentURL else {
            await loadHistory(channel)
            return 120
        }
        do {
            let (song, nextUpdate) = try await API.current(from: url)
            guard !Task.isCancelled, selected?.id == channel.id else { return 60 }
            if song?.id != nowPlaying?.id || historyLoading {
                nowPlaying = song
                player.updateNowPlaying(song: song, channel: channel)
                if announce, let song, notificationsEnabled, player.isPlaying {
                    Notifier.post(song: song, channel: channel)
                }
                await loadHistory(channel)
            }
            // The API tells us when the song ends, so we check right after that.
            let wait = (nextUpdate ?? song?.end).map { $0.timeIntervalSinceNow + 3 } ?? 30
            return min(max(wait, 5), 120)
        } catch {
            // Don't leave the playlist spinning after a failed request; the next poll retries.
            if selected?.id == channel.id { historyLoading = false }
            return 30
        }
    }

    private func loadHistory(_ channel: Channel) async {
        guard let url = channel.playlistURL else { return }
        let songs = try? await API.history(from: url)
        guard !Task.isCancelled, selected?.id == channel.id else { return }
        guard let songs else {
            historyLoading = false
            return
        }
        let current = nowPlaying
        let newHistory = songs
            .filter { song in
                guard let current else { return true }
                return !(song.title.caseInsensitiveCompare(current.title) == .orderedSame
                         && song.artist.caseInsensitiveCompare(current.artist) == .orderedSame)
            }
            .sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }
        withTransaction(Transaction(animation: nil)) {
            history = newHistory
            historyRevision &+= 1
            historyLoading = false
        }
    }
}

/// One radio's channel list, or why it failed to load.
private struct SourceLoad: Sendable {
    let name: String
    let channels: [Channel]
    let error: String?
}
