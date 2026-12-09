import AppKit
import AVFoundation
import MediaPlayer

/// Plays a live stream and keeps Control Center and the media keys in sync.
@MainActor
final class AudioPlayer: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published var volume: Double {
        didSet {
            player.volume = Float(volume)
            UserDefaults.standard.set(volume, forKey: "volume")
        }
    }

    var onNext: (() -> Void)?
    /// Called when the stream fails or stalls (before the automatic reconnect).
    var onFailure: (() -> Void)?
    var onPrevious: (() -> Void)?
    /// Called on the main actor when the song marker inside the stream changes, at the moment
    /// that part of the audio is heard (AVPlayer delivers ICY metadata in playback time).
    var onStreamMarker: ((_ marker: StreamMarker, _ isFirst: Bool) -> Void)?

    /// When the last marker arrived. AVPlayer delivers them in short bursts around a change.
    /// Plain properties, not published: they change constantly and nothing draws them.
    private(set) var lastMarkerAt: Date?
    /// When the current stream item was created, nil while stopped.
    private(set) var itemStartedAt: Date?
    private var lastMarker: StreamMarker?
    private var metadataReceiver: MetadataReceiver?
    private var metadataSequence = 0
    private var appliedSequence = 0

    private let player = AVPlayer()
    private var currentURL: URL?
    private var timeControlObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var itemObservers: [NSObjectProtocol] = []
    private var reconnectTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var nowPlayingInfo: [String: Any] = [:]

    init() {
        volume = (UserDefaults.standard.object(forKey: "volume") as? Double) ?? 0.7
        player.volume = Float(volume)
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            Task { @MainActor in self?.isBuffering = waiting }
        }
        setupRemoteCommands()
    }

    func play(url: URL) {
        currentURL = url
        reconnectTask?.cancel()
        reconnectTask = nil
        let item = AVPlayerItem(url: url)
        observe(item)
        attachMetadataOutput(to: item)
        player.replaceCurrentItem(with: item)
        player.play()
        isPlaying = true
        updatePlaybackState()
    }

    /// Pausing a live stream drops it, so resuming always picks up the live broadcast.
    func pause() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        resetMarkers()
        reconnectTask?.cancel()
        reconnectTask = nil
        isPlaying = false
        isBuffering = false
        updatePlaybackState()
    }

    func resume() {
        if let currentURL { play(url: currentURL) }
    }

    // MARK: Stream markers

    private func resetMarkers() {
        metadataReceiver = nil
        lastMarker = nil
        lastMarkerAt = nil
        itemStartedAt = nil
    }

    private func attachMetadataOutput(to item: AVPlayerItem) {
        resetMarkers()
        itemStartedAt = .now
        let receiver = MetadataReceiver { [weak self] groups in
            MainActor.assumeIsolated { self?.receive(groups, from: item) }
        }
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        output.setDelegate(receiver, queue: .main)
        item.add(output)
        metadataReceiver = receiver
    }

    private func receive(_ groups: [AVTimedMetadataGroup], from item: AVPlayerItem) {
        for group in groups {
            let items = group.items
            let hasAd = items.contains { ($0.identifier?.rawValue ?? "").hasPrefix("icy/Ad") }
            guard let titleItem = items.first(where: { $0.identifier?.rawValue == "icy/StreamTitle" }) else { continue }
            metadataSequence &+= 1
            let sequence = metadataSequence
            Task { @MainActor [weak self] in
                let raw = (try? await titleItem.load(.stringValue)) ?? ""
                // Loads can finish out of order: never let an older group undo a newer one.
                guard let self, sequence > self.appliedSequence,
                      self.player.currentItem === item else { return }
                self.appliedSequence = sequence
                self.lastMarkerAt = .now
                let marker = StreamMarker(raw: raw, isAd: hasAd)
                guard marker != self.lastMarker else { return }
                let isFirst = self.lastMarker == nil
                self.lastMarker = marker
                self.onStreamMarker?(marker, isFirst)
            }
        }
    }

    // MARK: Reconnect

    private func observe(_ item: AVPlayerItem) {
        for observer in itemObservers { NotificationCenter.default.removeObserver(observer) }
        itemObservers.removeAll()
        let center = NotificationCenter.default
        for name in [Notification.Name.AVPlayerItemPlaybackStalled, .AVPlayerItemFailedToPlayToEndTime] {
            itemObservers.append(center.addObserver(forName: name, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleReconnect() }
            })
        }
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let failed = item.status == .failed
            Task { @MainActor in if failed { self?.scheduleReconnect() } }
        }
    }

    private func scheduleReconnect() {
        guard isPlaying, reconnectTask == nil, let url = currentURL else { return }
        onFailure?()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.reconnectTask = nil
            guard self.isPlaying, self.player.timeControlStatus != .playing else { return }
            self.play(url: url)
        }
    }

    // MARK: Now Playing / media keys

    func updateNowPlaying(song: Song?, channel: Channel) {
        nowPlayingInfo = [
            MPMediaItemPropertyTitle: song?.title ?? channel.title,
            MPMediaItemPropertyArtist: song?.artist ?? channel.source.name,
            MPMediaItemPropertyAlbumTitle: "\(channel.source.name) · \(channel.title)",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
        updatePlaybackState()

        artworkTask?.cancel()
        guard let artURL = song?.artURL ?? channel.largeCoverURL else { return }
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: artURL),
                  let image = NSImage(data: data),
                  !Task.isCancelled, let self else { return }
            self.nowPlayingInfo[MPMediaItemPropertyArtwork] = Self.makeArtwork(image)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = self.nowPlayingInfo
        }
    }

    // Built outside the main actor: the system calls the handler on a background queue.
    nonisolated private static func makeArtwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func updatePlaybackState() {
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isPlaying { self.pause() } else { self.resume() }
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onNext?() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onPrevious?() }
            return .success
        }
    }
}

/// What the stream says is on air right now, from its ICY StreamTitle ("Artist - Title").
struct StreamMarker: Equatable {
    let raw: String
    let artist: String
    let title: String
    /// The stream also sent AdTitle / Advertiser / AdCreativeId: an ad is playing.
    let isAd: Bool

    init(raw: String, isAd: Bool) {
        let text = API.clean(raw)
        self.raw = text
        self.isAd = isAd
        if let range = text.range(of: " - ") {
            artist = API.clean(String(text[..<range.lowerBound]))
            title = API.clean(String(text[range.upperBound...]))
        } else {
            artist = ""
            title = text
        }
    }
}

/// The metadata output's delegate; forwards each batch of timed metadata groups.
private final class MetadataReceiver: NSObject, AVPlayerItemMetadataOutputPushDelegate {
    private let handler: ([AVTimedMetadataGroup]) -> Void
    init(handler: @escaping ([AVTimedMetadataGroup]) -> Void) { self.handler = handler }

    func metadataOutput(_ output: AVPlayerItemMetadataOutput,
                        didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                        from track: AVPlayerItemTrack?) {
        handler(groups)
    }
}
