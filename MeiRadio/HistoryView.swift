import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var store: RadioStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Last hour playlist").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if !store.history.isEmpty && !store.historyLoading {
                    Text("\(store.history.count) songs").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 12)
            .padding(.bottom, 6)

            if store.historyLoading && store.history.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.history.isEmpty {
                ContentUnavailableView("No songs yet",
                                       systemImage: "music.note.list",
                                       description: Text("Songs played on this channel in the last hour show up here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(store.history) { song in
                    HistoryRow(song: song, stationLogo: store.selected?.coverURL)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .id(store.historyRevision)
                .transaction { $0.animation = nil }
            }
        }
    }
}

struct HistoryRow: View {
    let song: Song
    /// Shown in place of a cover the song doesn't have (or that fails to load).
    var stationLogo: URL? = nil

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let start = song.start {
                    Text(start, format: .dateTime.hour().minute())
                } else {
                    Text("")
                }
            }
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 44, alignment: .trailing)

            Artwork(url: song.artURL, size: 34, cornerRadius: 5, fallbackURL: stationLogo)

            Text(song.title)
                .fontWeight(.semibold)
                .lineLimit(1)
                .layoutPriority(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(song.artist)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Always reserve the link's space so the columns line up on every row.
            Group {
                if let url = song.appleMusicURL {
                    Link(destination: url) { Image(systemName: "arrow.up.forward.app") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Open in Apple Music")
                } else {
                    Image(systemName: "arrow.up.forward.app").hidden()
                }
            }
            .fixedSize()
        }
        .padding(.vertical, 2)
    }
}
