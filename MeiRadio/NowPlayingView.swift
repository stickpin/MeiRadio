import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject private var store: RadioStore
    let channel: Channel

    var body: some View {
        NowPlayingContent(store: store, player: store.player, channel: channel)
    }
}

/// Observes the player itself: player changes (buffering, play/pause) no longer go through
/// the store, so they don't re-render the sidebar.
private struct NowPlayingContent: View {
    let store: RadioStore
    @ObservedObject var player: AudioPlayer
    let channel: Channel

    var body: some View {
        let isPlaying = player.isPlaying
        // While paused the song info is stale, so show the station instead.
        let song = isPlaying ? store.nowPlaying : nil

        HStack(alignment: .center, spacing: 22) {
            Group {
                if isPlaying {
                    Artwork(url: song?.artURL ?? channel.largeCoverURL, size: 160, cornerRadius: 12, tint: channel.source.color)
                        .id(song?.id ?? channel.id)
                } else {
                    Artwork(url: channel.largeCoverURL, size: 160, cornerRadius: 12, tint: channel.source.color)
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(0.25))
                        }
                        .id("paused-\(channel.id)")
                }
            }
            .shadow(color: .black.opacity(0.25), radius: 10, y: 6)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if isPlaying { LiveBadge() } else { PausedBadge() }
                    Text("\(channel.source.name) · \(channel.title)".uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(isPlaying ? (song?.title ?? channel.title) : "\(channel.source.name) \(channel.title)")
                    .font(.system(size: 24, weight: .bold))
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text(isPlaying ? (song?.artist ?? channel.detail ?? channel.source.name) : "Press play to listen live")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .textSelection(.enabled)

                if let start = song?.start, let end = song?.end, end > start {
                    SongProgress(start: start, end: end)
                        .frame(maxWidth: 420)
                        .padding(.top, 8)
                }

                controls.padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
        }
        .padding(22)
        .animation(.easeInOut(duration: 0.2), value: isPlaying)
    }

    private var controls: some View {
        let isFavorite = store.favorites.contains(channel.id)
        return HStack(spacing: 14) {
            Button { store.step(-1) } label: { Image(systemName: "backward.fill") }
                .help("Previous station")
            Button { store.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
                    .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                    .background(Circle().fill(.primary))
            }
            .help(player.isPlaying ? "Pause" : "Play")
            Button { store.step(1) } label: { Image(systemName: "forward.fill") }
                .help("Next station")
            Button { store.toggleFavorite(channel) } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .foregroundStyle(isFavorite ? AnyShapeStyle(Color.yellow) : AnyShapeStyle(.secondary))
            }
            .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
            if let url = store.nowPlaying?.appleMusicURL {
                // Hidden rather than removed while paused, so the volume slider doesn't shift.
                let isPlaying = player.isPlaying
                Link(destination: url) { Image(systemName: "music.note") }
                    .help("Open in Apple Music")
                    .opacity(isPlaying ? 1 : 0)
                    .allowsHitTesting(isPlaying)
                    .accessibilityHidden(!isPlaying)
            }
            if player.isBuffering {
                ProgressView().controlSize(.small)
            }
            HStack(spacing: 6) {
                Image(systemName: "speaker.fill").font(.caption)
                Slider(value: Binding(get: { player.volume }, set: { player.volume = $0 }), in: 0...1)
                    .frame(width: 90)
                    .controlSize(.small)
                Image(systemName: "speaker.wave.3.fill").font(.caption)
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 6)
        }
        .buttonStyle(.plain)
        .font(.title3)
    }
}

struct LiveBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(.red).frame(width: 6, height: 6)
            Text("LIVE").font(.caption2.weight(.bold)).foregroundStyle(.red)
        }
    }
}

struct PausedBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(.orange).frame(width: 6, height: 6)
            Text("PAUSED").font(.caption2.weight(.bold)).foregroundStyle(.orange)
        }
    }
}

struct SongProgress: View {
    let start: Date
    let end: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let fraction = min(max(context.date.timeIntervalSince(start) / end.timeIntervalSince(start), 0), 1)
            VStack(spacing: 3) {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                HStack {
                    Text(start, format: .dateTime.hour().minute())
                    Spacer()
                    Text(end, format: .dateTime.hour().minute())
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        }
    }
}
