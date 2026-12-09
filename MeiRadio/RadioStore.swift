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

    // Live data of the selected channel. `nowPlaying` is what's shown: `currentSong` while it's
    // fresh, nil (the station) while it's stale or unknown.
    /// The last song the current-song API returned, shown or not.
    private var currentSong: Song?
    /// The songs of the last playlist that loaded, oldest first.
    private var playlistSongs: [Song] = []
    private var playlistLoadedAt: Date?
    private var lastCurrentSuccess: Date?
    private var pollingSince: Date?
    private var lastAnnouncedID: String?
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

    /// Loads the stations unless they're loaded or loading. Called by whichever window appears;
    /// the load isn't tied to that window, so closing it (e.g. switching to the mini player at
    /// launch) doesn't cancel it.
    func loadIfNeeded() {
        guard channels.isEmpty, !isLoading else { return }
        Task { await load() }
    }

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
        currentSong = nil
        playlistSongs = []
        playlistLoadedAt = nil
        lastCurrentSuccess = nil
        lastAnnouncedID = nil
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

    private enum Poll {
        static let minInterval: TimeInterval = 10
        static let maxInterval: TimeInterval = 120
        static let backoff: [TimeInterval] = [15, 30, 60, 120, 300]
        /// How long after its end a song still counts as current: the API updates a few seconds late.
        static let endGrace: TimeInterval = 60
        /// How long without one successful current-song answer before the song counts as unknown.
        static let silenceLimit: TimeInterval = 120
        /// Songs overlap by up to ~30 s, so the playlist can list the next song before the
        /// current-song API switches. Only after this long does a newer playlist song win.
        static let playlistGrace: TimeInterval = 60
        static let playlistMaxAge: TimeInterval = 180
        /// How often staleness is re-checked while waiting for the next request.
        static let checkInterval: TimeInterval = 5
    }

    /// What one current-song request found.
    private enum PollResult {
        case fresh(wait: TimeInterval)
        case staleOrFailed
        case gone
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        pollingSince = nil
    }

    /// One loop per selected channel, so there is never more than one request in flight.
    private func startPolling(_ channel: Channel) {
        pollTask?.cancel()
        pollingSince = .now
        pollTask = Task { [weak self] in
            var isFirst = true
            var failures = 0
            while !Task.isCancelled {
                guard let result = await self?.refresh(channel, announce: !isFirst) else { return }
                isFirst = false
                let delay: TimeInterval
                switch result {
                case .gone:
                    return
                case .fresh(let wait):
                    failures = 0
                    delay = wait
                case .staleOrFailed:
                    failures += 1
                    let base = Poll.backoff[min(failures, Poll.backoff.count) - 1]
                    delay = base * Double.random(in: 0.8...1.2)
                }
                // Sleep in short steps and re-check staleness in between, so a song that runs
                // out while we back off is replaced by the station without waiting for a request.
                let wake = Date.now.addingTimeInterval(delay)
                while !Task.isCancelled {
                    let left = wake.timeIntervalSinceNow
                    if left <= 0 { break }
                    try? await Task.sleep(nanoseconds: UInt64(min(left, Poll.checkInterval) * 1_000_000_000))
                    guard let self, !Task.isCancelled, self.selected?.id == channel.id else { return }
                    self.updateDisplay(channel, announce: true)
                }
            }
        }
    }

    /// Fetches the current song (and the playlist when needed), then updates what's shown.
    private func refresh(_ channel: Channel, announce: Bool) async -> PollResult {
        guard let url = channel.currentURL else {
            await loadHistory(channel)
            return .fresh(wait: Poll.maxInterval)
        }
        let answer: (song: Song?, nextUpdate: Date?)
        do {
            answer = try await API.current(from: url)
        } catch {
            guard !Task.isCancelled, selected?.id == channel.id else { return .gone }
            if playlistIsOld { await loadHistory(channel) }
            // Don't leave the playlist spinning after a failed request.
            historyLoading = false
            updateDisplay(channel, announce: announce)
            return .staleOrFailed
        }
        guard !Task.isCancelled, selected?.id == channel.id else { return .gone }

        lastCurrentSuccess = .now
        let changed = answer.song?.id != currentSong?.id
        currentSong = answer.song
        if changed || historyLoading || playlistIsOld {
            await loadHistory(channel)
            guard !Task.isCancelled, selected?.id == channel.id else { return .gone }
        }
        updateDisplay(channel, announce: announce)

        if let song = answer.song, isStale(song) { return .staleOrFailed }
        // The API tells us when the song ends, so we check right after that.
        let wait = (answer.nextUpdate ?? answer.song?.end).map { $0.timeIntervalSinceNow + 3 } ?? 30
        return .fresh(wait: min(max(wait, Poll.minInterval), Poll.maxInterval))
    }

    private var playlistIsOld: Bool {
        playlistLoadedAt.map { Date.now.timeIntervalSince($0) > Poll.playlistMaxAge } ?? true
    }

    /// A song is stale once it ended over a minute ago, once the playlist has a newer song, or
    /// when the current-song API hasn't answered for two minutes while playing.
    private func isStale(_ song: Song, now: Date = .now) -> Bool {
        if let end = song.end, end.addingTimeInterval(Poll.endGrace) < now { return true }
        if let start = song.start, let newest = playlistSongs.last, let newestStart = newest.start,
           newestStart > start, newestStart.addingTimeInterval(Poll.playlistGrace) < now,
           !Self.sameSong(newest, song) {
            return true
        }
        if let since = pollingSince {
            let last = max(lastCurrentSuccess ?? since, since)
            if now.timeIntervalSince(last) > Poll.silenceLimit { return true }
        }
        return false
    }

    /// Shows the current song while it's fresh and the station otherwise, in the window and in
    /// Control Center. Rebuilds the playlist when the shown song changes.
    private func updateDisplay(_ channel: Channel, announce: Bool) {
        let shown = currentSong.flatMap { isStale($0) ? nil : $0 }
        guard shown?.id != nowPlaying?.id else { return }
        nowPlaying = shown
        player.updateNowPlaying(song: shown, channel: channel)
        if let shown, shown.id != lastAnnouncedID {
            if announce, notificationsEnabled, player.isPlaying {
                Notifier.post(song: shown, channel: channel)
            }
            lastAnnouncedID = shown.id
        }
        rebuildHistory()
    }

    /// Loads the playlist. On failure the list already shown stays.
    private func loadHistory(_ channel: Channel) async {
        guard let url = channel.playlistURL else { return }
        let songs = try? await API.history(from: url)
        guard !Task.isCancelled, selected?.id == channel.id else { return }
        guard let songs else {
            historyLoading = false
            return
        }
        playlistSongs = songs
        playlistLoadedAt = .now
        rebuildHistory()
    }

    /// The playlist newest first, without the song shown above it.
    private func rebuildHistory() {
        let current = nowPlaying
        let newHistory = playlistSongs
            .filter { song in current.map { !Self.sameSong(song, $0) } ?? true }
            .sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }
        let unchanged = newHistory == history && !historyLoading
        guard !unchanged else { return }
        withTransaction(Transaction(animation: nil)) {
            history = newHistory
            historyRevision &+= 1
            historyLoading = false
        }
    }

    private static func sameSong(_ a: Song, _ b: Song) -> Bool {
        a.title.caseInsensitiveCompare(b.title) == .orderedSame
            && a.artist.caseInsensitiveCompare(b.artist) == .orderedSame
    }
}

/// One radio's channel list, or why it failed to load.
private struct SourceLoad: Sendable {
    let name: String
    let channels: [Channel]
    let error: String?
}
