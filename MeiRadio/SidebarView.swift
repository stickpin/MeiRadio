import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var store: RadioStore

    var body: some View {
        List(selection: Binding(get: { store.selected?.id }, set: { store.select(id: $0) })) {
            let favorites = store.favoriteChannels
            if !favorites.isEmpty {
                Section("Favorites") {
                    ForEach(favorites) { StationRow(channel: $0).tag($0.id) }
                }
            }
            ForEach(RadioSource.all) { source in
                Section(isExpanded: expanded(source)) {
                    ForEach(store.channels(in: source)) { StationRow(channel: $0).tag($0.id) }
                } header: {
                    HStack {
                        Text(source.name)
                        Spacer()
                        Text("\(store.channelCount(in: source))").foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $store.searchText, placement: .sidebar, prompt: "Search channels")
        .overlay {
            if store.channels.isEmpty {
                if store.isLoading {
                    ProgressView()
                } else if let error = store.loadError {
                    ContentUnavailableView {
                        Label("Couldn't load stations", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { Task { await store.load() } }
                    }
                }
            }
        }
    }

    private func expanded(_ source: RadioSource) -> Binding<Bool> {
        Binding(
            get: { store.expandedSources.contains(source.id) || !store.searchText.isEmpty },
            set: { isOpen in
                if isOpen { store.expandedSources.insert(source.id) } else { store.expandedSources.remove(source.id) }
            }
        )
    }
}

struct StationRow: View {
    @EnvironmentObject private var store: RadioStore
    let channel: Channel
    @State private var isHovering = false

    var body: some View {
        let isFavorite = store.favorites.contains(channel.id)
        let isCurrent = store.selected?.id == channel.id

        HStack(spacing: 9) {
            HStack(spacing: 9) {
                StationIcon(channel: channel, size: 28)
                Text(channel.title).lineLimit(1)
                Spacer(minLength: 4)
                if isCurrent && store.player.isPlaying {
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative, options: .repeating)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            // Clicking the selected station doesn't change the list selection, so a tap resumes it.
            // Kept off the star button so favoriting doesn't start playback.
            .simultaneousGesture(TapGesture().onEnded { store.activate(channel) })
            Button {
                store.toggleFavorite(channel)
            } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .foregroundStyle(isFavorite ? AnyShapeStyle(Color.yellow) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.plain)
            .opacity(isFavorite || isHovering ? 1 : 0)
            .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .help("\(channel.source.name) · \(channel.title)")
        .contextMenu {
            Button(isFavorite ? "Remove from Favorites" : "Add to Favorites") { store.toggleFavorite(channel) }
        }
    }
}

/// The channel's streamCover image with a dot showing which radio it belongs to.
struct StationIcon: View {
    let channel: Channel
    let size: CGFloat

    var body: some View {
        let dot = max(8, size * 0.3)
        Artwork(url: channel.coverURL, size: size, cornerRadius: size * 0.22, tint: channel.source.color)
            .overlay(alignment: .bottomTrailing) {
                Circle()
                    .fill(channel.source.color)
                    .frame(width: dot, height: dot)
                    .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                    .offset(x: 2, y: 2)
            }
    }
}

struct Artwork: View {
    let url: URL?
    let size: CGFloat
    var cornerRadius: CGFloat = 8
    var tint: Color = .gray

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [tint.opacity(0.55), tint.opacity(0.25)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    if size > 60 {
                        Image(systemName: "music.note").font(.system(size: size * 0.3)).foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
