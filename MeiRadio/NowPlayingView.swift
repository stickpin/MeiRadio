import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject private var store: RadioStore
    let channel: Channel

    var body: some View {
        let song = store.nowPlaying

        HStack(alignment: .center, spacing: 22) {
            Artwork(url: song?.artURL ?? channel.largeCoverURL, size: 160, cornerRadius: 12, tint: channel.source.color)
                .shadow(color: .black.opacity(0.25), radius: 10, y: 6)
                .id(song?.id ?? channel.id)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    LiveBadge()
                    Text("\(channel.source.name) · \(channel.title)".uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(song?.title ?? channel.title)
                    .font(.system(size: 24, weight: .bold))
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text(song?.artist ?? channel.detail ?? channel.source.name)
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
    }

    private var controls: some View {
        let isFavorite = store.favorites.contains(channel.id)
        return HStack(spacing: 14) {
            Button { store.step(-1) } label: { Image(systemName: "backward.fill") }
                .help("Previous station")
            Button { store.togglePlay() } label: {
                Image(systemName: store.player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
                    .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                    .background(Circle().fill(.primary))
            }
            .help(store.player.isPlaying ? "Pause" : "Play")
            Button { store.step(1) } label: { Image(systemName: "forward.fill") }
                .help("Next station")
            Button { store.toggleFavorite(channel) } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .foregroundStyle(isFavorite ? AnyShapeStyle(Color.yellow) : AnyShapeStyle(.secondary))
            }
            .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
            if let url = store.nowPlaying?.appleMusicURL {
                Link(destination: url) { Image(systemName: "music.note") }
                    .help("Open in Apple Music")
            }
            if store.player.isBuffering {
                ProgressView().controlSize(.small)
            }
            HStack(spacing: 6) {
                Image(systemName: "speaker.fill").font(.caption)
                Slider(value: Binding(get: { store.player.volume }, set: { store.player.volume = $0 }), in: 0...1)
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
