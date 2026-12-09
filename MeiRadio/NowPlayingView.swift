import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject private var store: RadioStore
    let channel: Channel

    var body: some View {
        // The store's values are passed in as plain values: the store itself isn't observed
        // below, so only a changed value makes SwiftUI redraw the header.
        NowPlayingContent(store: store, player: store.player, channel: channel,
                          nowPlaying: store.nowPlaying,
                          isFavorite: store.favorites.contains(channel.id))
    }
}

/// Observes the player itself: player changes (buffering, play/pause) no longer go through
/// the store, so they don't re-render the sidebar. The store isn't observed here: everything
/// shown from it comes in as a value (`nowPlaying`, `isFavorite`); `store` is only for actions.
private struct NowPlayingContent: View {
    let store: RadioStore
    @ObservedObject var player: AudioPlayer
    let channel: Channel
    let nowPlaying: Song?
    let isFavorite: Bool

    var body: some View {
        let isPlaying = player.isPlaying
        // While paused the song info is stale, so show the station instead.
        let song = isPlaying ? nowPlaying : nil

        HStack(alignment: .center, spacing: 22) {
            Group {
                if isPlaying {
                    Artwork(url: song?.artURL ?? channel.largeCoverURL, size: 160, cornerRadius: 12,
                            tint: channel.source.color, fallbackURL: channel.largeCoverURL)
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
                    .lineLimit(1)   // one line in every state, so the header never changes height
                    .textSelection(.enabled)
                Text(isPlaying ? (song?.artist ?? channel.detail ?? channel.source.name)
                     : String(localized: "Press play to listen live"))
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .textSelection(.enabled)

                // The progress bar's space is always reserved (hidden when there's no song
                // timing yet, or while paused), so the header keeps its height while a new
                // station loads and nothing below it jumps.
                Group {
                    if let start = song?.start, let end = song?.end, end > start {
                        SongProgress(start: start, end: end)
                    } else {
                        SongProgress(start: .distantPast, end: .distantPast.addingTimeInterval(1))
                            .opacity(0)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: Self.trackWidth)
                .padding(.top, 8)

                // Same max width as the progress bar, so the volume group's trailing edge
                // lines up with the bar's trailing edge.
                controls
                    .frame(maxWidth: Self.trackWidth)
                    .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
        }
        .frame(minHeight: 160)
        .padding(22)
        .animation(.easeInOut(duration: 0.2), value: isPlaying)
    }

    private static let trackWidth: CGFloat = 420

    private var controls: some View {
        HStack(spacing: 14) {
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
            if let url = nowPlaying?.appleMusicURL {
                // Hidden rather than removed while paused, so the volume slider doesn't shift.
                let isPlaying = player.isPlaying
                Link(destination: url) { Image(systemName: "music.note") }
                    .help("Open in Apple Music")
                    .opacity(isPlaying ? 1 : 0)
                    .allowsHitTesting(isPlaying)
                    .accessibilityHidden(!isPlaying)
            }
            // Fixed slot, always reserved, so showing the spinner never shifts anything.
            ProgressView()
                .controlSize(.small)
                .frame(width: 16, height: 16)
                .opacity(player.isBuffering ? 1 : 0)
                .accessibilityHidden(!player.isBuffering)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Image(systemName: "speaker.fill").font(.caption)
                Slider(value: Binding(get: { player.volume }, set: { player.volume = $0 }), in: 0...1)
                    .frame(width: 90)
                    .controlSize(.small)
                Image(systemName: "speaker.wave.3.fill").font(.caption)
            }
            .foregroundStyle(.secondary)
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
