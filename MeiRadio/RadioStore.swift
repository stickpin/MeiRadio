import Combine
import OSLog
import SwiftUI

private let syncLog = Logger(subsystem: "MeiRadio", category: "sync")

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
    /// Set by ⌘F; the search field takes the keyboard and clears it.
    @Published var wantsSearchFocus = false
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
    /// What the last shown song was announced as (see `announceKey`).
    private var lastAnnouncedKey: String?
    private var playingChanges: AnyCancellable?

    // Stream sync. current.json changes when the playout system starts a song, but the audio
    // reaches us 1 to 2 minutes later (stream servers plus AVPlayer's ~30 s buffer). The song
    // marker inside the stream (ICY StreamTitle) arrives in playback time, so while the stream
    // sends markers it decides *when* the song changes and the JSON songs supply the details.
    /// The latest marker heard in the stream.
    private var marker: StreamMarker?
    /// When that marker was heard, and whether it was the first of its stream (joined mid-song).
    private var markerChangedAt: Date?
    private var markerIsFirst = true
    /// JSON start of the last stream song matched: playlist songs after it are still unheard.
    private var lastHeardStart: Date?
    /// Since when a stream song is shown that no JSON song matches yet.
    private var unmatchedSince: Date?
    /// Every JSON song seen on this channel, so a marker still finds its song after the
    /// current-song API has moved on.
    private var knownSongs: [String: Song] = [:]
    /// Measured delay from a song's JSON start to hearing it, per channel; used for the song
    /// playing when a stream starts.
    private var heardDelay: [String: TimeInterval] = [:]
    /// Set when a stream song has no JSON match: the poll loop fetches again early.
    private var wantsEarlyRefresh = false
    /// Covers found on NRJ's image server by the file name it uses ("artist-title.jpg"), per
    /// marker, for stream songs current.json hasn't caught up with (or has no cover for).
    private var guessedCovers: [String: URL] = [:]
    private var coverGuessesTried: Set<String> = []
    /// The JSON song the shown stream song was matched to.
    private var shownSourceID: String?
    private var lastRequestAt: Date?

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
                    // A new stream: what was heard before the pause says nothing about it.
                    self.marker = nil
                    self.lastHeardStart = nil
                    self.unmatchedSince = nil
                    if let channel = self.selected { self.startPolling(channel) }
                } else {
                    self.stopPolling()
                    // Paused before the new station's playlist arrived: still fetch it once.
                    if self.historyLoading, let channel = self.selected {
                        self.pollTask = Task { [weak self] in await self?.loadHistory(channel) }
                    }
                }
            }
        player.onStreamMarker = { [weak self] marker, isFirst in
            self?.streamMarkerChanged(marker, isFirst: isFirst)
        }
        player.onFailure = { [weak self] in
            guard let self, self.selected?.source.kind == .bob else { return }
            Task { await self.refreshBobStations(force: false) }
        }
        player.onNext = { [weak self] in self?.step(1) }
        player.onPrevious = { [weak self] in self?.step(-1) }
    }

    // MARK: Lists

    var favoriteChannels: [Channel] {
        channels.filter { favorites.contains($0.id) && matchesSearch($0) }.sorted(by: Self.byName)
    }

    /// A radio's channels in sidebar order: by group, then by name.
    func channels(in source: RadioSource) -> [Channel] {
        channels.filter { $0.sourceID == source.id && matchesSearch($0) }.sorted(by: Self.bySection)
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
            channels.filter { $0.sourceID == source.id && !favorites.contains($0.id) }.sorted(by: Self.bySection)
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

    static func bySection(_ a: Channel, _ b: Channel) -> Bool {
        let groupA = a.group?.order ?? 0, groupB = b.group?.order ?? 0
        if groupA != groupB { return groupA < groupB }
        if a.rank != b.rank { return a.rank < b.rank }
        return byName(a, b)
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
            errors.append(String(localized: "No stations were returned."))
        }

        channels = loaded
        isLoading = false
        // Load every station icon now, so expanding a section never shows placeholders.
        ImageCache.shared.prefetch(loaded.compactMap(\.coverURL))
        loadError = errors.isEmpty ? nil : errors.joined(separator: "\n")

        refreshBobStationsIfDue()

        if selected == nil {
            let last = defaults.string(forKey: Keys.lastChannel)
            let start = channels.first { $0.id == last }
                ?? favoriteChannels.first
                ?? channels.first { $0.isDefault }
            if let start { select(start, autoplay: true) }
        }
    }

    /// Radio BOB!'s station list is stored; build it again in the background once a week.
    private func refreshBobStationsIfDue() {
        Task {
            guard await BobCatalog.shared.isDue else { return }
            await refreshBobStations(force: true)
        }
    }

    /// Builds Radio BOB!'s station list again and swaps it in, keeping the selection.
    /// Without `force` it runs at most once an hour (it's called when a stream fails).
    private func refreshBobStations(force: Bool) async {
        guard let source = RadioSource.all.first(where: { $0.kind == .bob }),
              let stations = try? await BobCatalog.shared.refresh(force: force) else { return }
        let fresh = BobSource.channels(from: stations, source: source)
        guard !fresh.isEmpty else { return }
        let others = channels.filter { $0.sourceID != source.id }
        let old = channels.filter { $0.sourceID == source.id }
        guard Set(fresh) != Set(old) else { return }
        channels = others + fresh
        ImageCache.shared.prefetch(fresh.compactMap(\.coverURL))
        // The playing station changed (a new stream address): switch to the new one.
        if let current = selected, current.sourceID == source.id,
           let updated = fresh.first(where: { $0.id == current.id }), updated != current {
            let wasPlaying = player.isPlaying
            selected = nil
            select(updated, autoplay: wasPlaying)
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
        lastAnnouncedKey = nil
        marker = nil
        markerChangedAt = nil
        lastHeardStart = nil
        unmatchedSince = nil
        knownSongs = [:]
        wantsEarlyRefresh = false
        guessedCovers = [:]
        coverGuessesTried = []
        history = []
        historyLoading = channel.hasPlaylist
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
        /// AVPlayer passes markers on only around a change, not continuously. This long without
        /// one and the stream counts as having none (songs are 3 to 5 minutes).
        static let markerTimeout: TimeInterval = 8 * 60
        /// How long after a stream starts we wait for its first marker before using the JSON.
        static let firstMarkerWait: TimeInterval = 25
        /// JSON start to heard, until one song change on the channel has been measured.
        static let defaultHeardDelay: TimeInterval = 90
        /// How long to keep fetching every `minInterval` for a stream song without JSON match,
        /// and every `unmatchedFastInterval` during the first `unmatchedFastWindow` of that.
        static let unmatchedRetry: TimeInterval = 90
        static let unmatchedFastWindow: TimeInterval = 30
        static let unmatchedFastInterval: TimeInterval = 4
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
                    let step = self?.unmatchedSince == nil ? Poll.checkInterval : 1
                    try? await Task.sleep(nanoseconds: UInt64(min(left, step) * 1_000_000_000))
                    guard let self, !Task.isCancelled, self.selected?.id == channel.id else { return }
                    self.updateDisplay(channel, announce: true)
                    // A stream song without JSON details: fetch again early, unless backing off.
                    if self.wantsEarlyRefresh, failures == 0,
                       Date.now.timeIntervalSince(self.lastRequestAt ?? .distantPast) >= Poll.unmatchedFastInterval {
                        self.wantsEarlyRefresh = false
                        break
                    }
                }
            }
        }
    }

    /// Fetches the current song (and the playlist when needed), then updates what's shown.
    private func refresh(_ channel: Channel, announce: Bool) async -> PollResult {
        guard channel.hasSongData else {
            await loadHistory(channel)
            return .fresh(wait: Poll.maxInterval)
        }
        let answer: (song: Song?, nextUpdate: Date?)
        lastRequestAt = .now
        do {
            answer = try await API.current(for: channel)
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
        if answer.song?.id != currentSong?.id {
            syncLog.debug("json: \(answer.song.map { "\($0.artist) - \($0.title)" } ?? "none", privacy: .public)")
        }
        let changed = answer.song?.id != currentSong?.id
        currentSong = answer.song
        if let song = answer.song {
            remember([song])
            // Load the cover now: the audio usually reaches this song a little later.
            if let art = song.artURL { ImageCache.shared.prefetch([art]) }
        }
        if changed || historyLoading || playlistIsOld {
            await loadHistory(channel)
            guard !Task.isCancelled, selected?.id == channel.id else { return .gone }
        }
        updateDisplay(channel, announce: announce)

        if let song = answer.song, isStale(song) { return .staleOrFailed }
        // The API tells us when the song ends, so we check right after that.
        var wait = (answer.nextUpdate ?? answer.song?.end).map { $0.timeIntervalSinceNow + 3 } ?? 30
        if let since = unmatchedSince {
            let age = Date.now.timeIntervalSince(since)
            if age < Poll.unmatchedFastWindow { return .fresh(wait: Poll.unmatchedFastInterval) }
            if age < Poll.unmatchedRetry { wait = Poll.minInterval }
        }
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
        let shown: Song?
        let now = Date.now
        if markersActive(now), let marker {
            shown = streamSong(for: marker, channel: channel)
        } else if waitingForFirstMarker(now) {
            // The JSON is ahead of the audio: show the station until the stream says what plays.
            shown = nil
            unmatchedSince = nil
        } else {
            shown = currentSong.flatMap { isStale($0) ? nil : $0 }
            unmatchedSince = nil
        }
        guard shown != nowPlaying else { return }
        nowPlaying = shown
        syncLog.debug("shown: \(shown.map { "\($0.artist) - \($0.title)" } ?? "station", privacy: .public) [\(self.markersActive(now) ? "stream" : "json", privacy: .public)]")
        player.updateNowPlaying(song: shown, channel: channel)
        if let shown {
            let key = announceKey(for: shown)
            if key != lastAnnouncedKey {
                if announce, !shown.isAd, notificationsEnabled, player.isPlaying {
                    Notifier.post(song: shown, channel: channel)
                }
                lastAnnouncedKey = key
            }
        }
        rebuildHistory()
    }

    /// A stream song is announced once, also when its JSON details arrive after it was shown.
    private func announceKey(for song: Song) -> String {
        if markersActive(.now), let marker { return "stream|\(marker.raw)" }
        return song.id
    }

    // MARK: Stream sync

    private func streamMarkerChanged(_ newMarker: StreamMarker, isFirst: Bool) {
        guard let channel = selected else { return }
        shownSourceID = nil
        syncLog.debug("marker: \(newMarker.raw, privacy: .public) ad=\(newMarker.isAd) first=\(isFirst)")
        marker = newMarker
        markerChangedAt = .now
        markerIsFirst = isFirst
        unmatchedSince = nil
        updateDisplay(channel, announce: !isFirst)
    }

    /// The stream is sending markers right now.
    private func markersActive(_ now: Date) -> Bool {
        guard player.isPlaying, marker != nil, let last = player.lastMarkerAt else { return false }
        return now.timeIntervalSince(last) < Poll.markerTimeout
    }

    /// A stream just started and hasn't sent its first marker yet.
    private func waitingForFirstMarker(_ now: Date) -> Bool {
        guard player.isPlaying, player.lastMarkerAt == nil, let started = player.itemStartedAt else { return false }
        return now.timeIntervalSince(started) < Poll.firstMarkerWait
    }

    /// What to show for a stream marker: the matching JSON song with its timing moved to when it
    /// is heard, the stream's own text until the JSON catches up, an ad, or nil for the station.
    private func streamSong(for marker: StreamMarker, channel: Channel) -> Song? {
        if marker.isAd {
            return Song(id: "ad|\(channel.id)",
                        title: String(localized: "Advertisement", comment: "Shown as the song title while the stream plays an ad"),
                        artist: "\(channel.source.name) \(channel.title)",
                        start: nil, end: nil, artURL: nil, appleMusicURL: nil, isAd: true)
        }
        let artistKey = Self.normalized(marker.artist)
        if Self.normalized(marker.title).isEmpty
            || artistKey.hasPrefix(Self.normalized(channel.source.name)) {
            return nil   // jingle, show or station ident
        }
        guard let match = bestMatch(for: marker) else {
            if unmatchedSince == nil {
                unmatchedSince = .now
                wantsEarlyRefresh = true
            }
            let title = NameCase.title(marker.title)
            let artist = NameCase.artist(marker.artist)
            guessCover(for: marker)
            return Song(id: "stream|\(marker.raw)", title: title, artist: artist,
                        start: nil, end: nil, artURL: guessedCovers[marker.raw], appleMusicURL: nil)
        }
        unmatchedSince = nil
        shownSourceID = match.id
        // Some JSON songs carry the station picture instead of a cover: try the cover file.
        var art = match.artURL
        if !(art?.path.contains("/covers/") ?? false) {
            guessCover(for: marker)
            art = guessedCovers[marker.raw] ?? art
        }
        guard let start = match.start else {
            return Song(id: match.id, title: match.title, artist: match.artist, start: nil, end: nil,
                        artURL: art, appleMusicURL: match.appleMusicURL)
        }
        lastHeardStart = start
        let delay: TimeInterval
        if !markerIsFirst, let heardAt = markerChangedAt {
            delay = heardAt.timeIntervalSince(start)
            if (0...600).contains(delay) { heardDelay[channel.id] = delay }
        } else {
            delay = heardDelay[channel.id] ?? Poll.defaultHeardDelay
        }
        return Song(id: match.id, title: match.title, artist: match.artist,
                    start: start.addingTimeInterval(delay),
                    end: match.end?.addingTimeInterval(delay),
                    artURL: art, appleMusicURL: match.appleMusicURL)
    }

    /// Looks for the marker's cover on NRJ's image server, once per marker, and shows it when
    /// it loads. Covers there are named "artist-title.jpg" in lowercase with underscores.
    private func guessCover(for marker: StreamMarker) {
        guard selected?.source.isNRJ == true, !marker.isAd, coverGuessesTried.insert(marker.raw).inserted,
              let url = Self.coverURL(artist: marker.artist, title: marker.title) else { return }
        let channelID = selected?.id
        Task { [weak self] in
            guard await ImageCache.shared.image(for: url) != nil, let self else { return }
            self.guessedCovers[marker.raw] = url
            guard let channel = self.selected, channel.id == channelID, self.marker == marker else { return }
            self.updateDisplay(channel, announce: true)
        }
    }

    static func coverURL(artist: String, title: String) -> URL? {
        func slug(_ text: String) -> String {
            let folded = API.clean(text).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .replacingOccurrences(of: "[\'’.]", with: "", options: .regularExpression)
            return folded.components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }.joined(separator: "_")
        }
        let a = slug(artist), t = slug(title)
        guard !a.isEmpty, !t.isEmpty else { return nil }
        return URL(string: "https://api.nrjnet.de/assets/images/cache/img_filter__600x600/assets/images/covers/\(a)-\(t).jpg")
    }

    private func remember(_ songs: [Song]) {
        for song in songs { knownSongs[song.id] = song }
        if knownSongs.count > 200 {
            let keep = knownSongs.values.sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }.prefix(100)
            knownSongs = Dictionary(keep.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }

    /// The JSON song a marker names: same title (loosely), sharing an artist word when both
    /// have artists; the most recent one if the song ran more than once.
    private func bestMatch(for marker: StreamMarker) -> Song? {
        let title = Self.titleKey(marker.title)
        guard !title.isEmpty else { return nil }
        let artists = Self.artistWords(marker.artist)
        var best: (song: Song, score: Int)?
        for song in knownSongs.values {
            let other = Self.titleKey(song.title)
            let titleMatches = other == title
                || (min(other.count, title.count) >= 5 && (other.hasPrefix(title) || title.hasPrefix(other)))
            guard titleMatches else { continue }
            let songArtists = Self.artistWords(song.artist)
            let shared = !artists.isDisjoint(with: songArtists)
            guard shared || artists.isEmpty || songArtists.isEmpty else { continue }
            // current.json and the playlist can list one song under different start times:
            // stay with the entry already shown, so the cover and progress don't jump.
            let isShown = song.id == shownSourceID
            let score = (shared ? 4 : 0) + (other == title ? 2 : 0) + (isShown ? 1 : 0)
            if let current = best {
                if score < current.score { continue }
                if score == current.score,
                   (song.start ?? .distantPast) <= (current.song.start ?? .distantPast) { continue }
            }
            best = (song, score)
        }
        return best?.song
    }

    /// Lowercased, without accents, punctuation or URL encoding; words joined by single spaces.
    static func normalized(_ text: String) -> String {
        let folded = API.clean(text).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let words = folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return words.joined(separator: " ")
    }

    /// A title without bracketed extras such as "(Radio Edit)".
    static func titleKey(_ title: String) -> String {
        let stripped = title.replacingOccurrences(of: "\\s*[\\(\\[][^\\)\\]]*[\\)\\]]", with: "",
                                                  options: .regularExpression)
        let key = normalized(stripped)
        return key.isEmpty ? normalized(title) : key
    }

    private static let artistFillers: Set<String> = ["feat", "ft", "featuring", "x", "and", "vs", "with", "the", "und", "mit"]

    static func artistWords(_ artist: String) -> Set<String> {
        Set(normalized(artist).split(separator: " ").map(String.init).filter { !artistFillers.contains($0) })
    }

    /// Loads the playlist. On failure the list already shown stays.
    private func loadHistory(_ channel: Channel) async {
        guard channel.hasPlaylist else { return }
        let songs = try? await API.history(for: channel)
        guard !Task.isCancelled, selected?.id == channel.id else { return }
        guard let songs else {
            historyLoading = false
            return
        }
        playlistSongs = songs
        playlistLoadedAt = .now
        remember(songs)
        rebuildHistory()
    }

    /// The playlist newest first, without the song shown above it.
    private func rebuildHistory() {
        let current = nowPlaying
        var heard = playlistSongs
        // While the stream decides what plays, songs it hasn't reached yet stay off the list.
        let now = Date.now
        if markersActive(now) || waitingForFirstMarker(now) {
            let cutoff = lastHeardStart
                ?? now.addingTimeInterval(-(selected.flatMap { heardDelay[$0.id] } ?? Poll.defaultHeardDelay))
            heard = heard.filter { ($0.start ?? .distantPast) <= cutoff }
        }
        let newHistory = heard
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
