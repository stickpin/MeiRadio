import SwiftUI

/// The station list. A ScrollView with plain rows instead of a List: on macOS a List (an
/// NSTableView) can't animate sections opening and closing smoothly, so the rows, headers,
/// selection and keyboard handling are drawn here to look like the native sidebar.
struct SidebarView: View {
    @EnvironmentObject private var store: RadioStore
    /// The row the arrow keys move from. A station can be listed twice (in Favorites and
    /// under its radio), so this is the row's key rather than the station's id.
    @State private var cursor: String?
    @FocusState private var isFocused: Bool
    /// Extra space below the list while a section closes, so the scroll view doesn't jump
    /// when its content gets shorter (see `toggle`).
    @State private var collapseSlack: CGFloat = 0
    @State private var collapseCount = 0
    @State private var scrollProbe = ScrollProbe()

    static let rowHeight: CGFloat = 40
    private static let animation = Animation.easeInOut(duration: 0.25)

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    let favorites = store.favoriteChannels
                    if !favorites.isEmpty {
                        SectionTitle(text: "Favorites")
                        ForEach(favorites) { channel in
                            row(channel, key: Self.key("favorites", channel))
                        }
                    }
                    ForEach(RadioSource.all) { source in
                        let isOpen = isExpanded(source)
                        // Clipped, so rows slide in and out from under the header.
                        VStack(alignment: .leading, spacing: 0) {
                            SourceHeader(source: source,
                                         count: store.channelCount(in: source),
                                         isExpanded: isOpen,
                                         isSearching: isSearching) { toggle(source) }
                                .id(SourceHeader.id(source))
                            if isOpen {
                                ForEach(Self.parts(store.channels(in: source))) { part in
                                    if let group = part.group {
                                        GroupTitle(text: group.title)
                                            .transition(.opacity.combined(with: .move(edge: .top)))
                                    }
                                    ForEach(part.channels) { channel in
                                        row(channel, key: Self.key(source.id, channel))
                                            .transition(.opacity.combined(with: .move(edge: .top)))
                                    }
                                }
                            }
                        }
                        .padding(.top, favorites.isEmpty && source == RadioSource.all.first ? 0 : 16)
                        .clipped()
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10 + collapseSlack)
                .background(ScrollProbeView(probe: scrollProbe))
            }
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { moveCursor(by: -1, proxy: proxy) }
            .onKeyPress(.downArrow) { moveCursor(by: 1, proxy: proxy) }
            .onKeyPress(.return) { playSelected() }
            .onKeyPress(.space) { playSelected() }
        }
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

    private func row(_ channel: Channel, key: String) -> some View {
        StationRow(channel: channel, isSelected: store.selected?.id == channel.id) {
            cursor = key
            isFocused = true
            store.activate(channel)
        }
        .id(key)
    }

    private static func key(_ section: String, _ channel: Channel) -> String {
        "\(section)|\(channel.id)"
    }

    private var isSearching: Bool { !store.searchText.isEmpty }

    /// A run of channels under one group title (or without a title, for radios without groups).
    private struct Part: Identifiable {
        let group: ChannelGroup?
        let channels: [Channel]
        var id: String { group?.rawValue ?? "all" }
    }

    /// Splits a section's channels (already in group order) into its groups.
    private static func parts(_ channels: [Channel]) -> [Part] {
        var parts: [Part] = []
        var start = channels.startIndex
        while start < channels.endIndex {
            let group = channels[start].group
            let end = channels[start...].firstIndex { $0.group != group } ?? channels.endIndex
            parts.append(Part(group: group, channels: Array(channels[start..<end])))
            start = end
        }
        return parts
    }

    private func isExpanded(_ source: RadioSource) -> Bool {
        store.expandedSources.contains(source.id) || isSearching
    }

    private func toggle(_ source: RadioSource) {
        guard !isSearching else { return }   // every section is open while searching
        guard store.expandedSources.contains(source.id) else {
            withAnimation(Self.animation) { _ = store.expandedSources.insert(source.id) }
            return
        }
        // The content gets shorter at once while the rows are still animating away. If the
        // list is scrolled near its end, the scroll view would jump to the new end in one go.
        // So keep the height for the length of the animation with extra space at the bottom,
        // scroll to where the list has to end up in step with the rows, then drop the space.
        let parts = Self.parts(store.channels(in: source))
        let removed = CGFloat(parts.reduce(0) { $0 + $1.channels.count }) * Self.rowHeight
            + CGFloat(parts.filter { $0.group != nil }.count) * GroupTitle.height
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { collapseSlack = removed }
        collapseCount += 1
        let count = collapseCount
        withAnimation(Self.animation) {
            _ = store.expandedSources.remove(source.id)
        } completion: {
            guard count == collapseCount else { return }   // another section is closing now
            withTransaction(instant) { collapseSlack = 0 }
        }
        scrollProbe.settle(removingHeight: removed, duration: 0.25)
    }

    // MARK: Keyboard

    /// The station rows on screen, top to bottom, with their keys.
    private var visibleRows: [(key: String, channel: Channel)] {
        var rows = store.favoriteChannels.map { (Self.key("favorites", $0), $0) }
        for source in RadioSource.all where isExpanded(source) {
            rows += store.channels(in: source).map { (Self.key(source.id, $0), $0) }
        }
        return rows
    }

    /// Up and down move the selection like they did in the list: the selected station plays.
    private func moveCursor(by delta: Int, proxy: ScrollViewProxy) -> KeyPress.Result {
        let rows = visibleRows
        guard !rows.isEmpty else { return .ignored }
        let selectedID = store.selected?.id
        let current = rows.firstIndex { $0.key == cursor && $0.channel.id == selectedID }
            ?? rows.firstIndex { $0.channel.id == selectedID }
        let next = current.map { min(max($0 + delta, 0), rows.count - 1) } ?? (delta > 0 ? 0 : rows.count - 1)
        let target = rows[next]
        cursor = target.key
        store.select(id: target.channel.id)
        proxy.scrollTo(target.key)
        return .handled
    }

    private func playSelected() -> KeyPress.Result {
        guard let channel = store.selected else { return .ignored }
        store.activate(channel)
        return .handled
    }
}

/// Reaches the AppKit scroll view behind the sidebar's ScrollView.
private final class ScrollProbe {
    weak var view: NSView?

    /// Animates the scroll position so it never ends up past the end of the list once
    /// `height` of content is gone. Leaves it alone when there's room enough.
    @MainActor
    func settle(removingHeight height: CGFloat, duration: TimeInterval) {
        guard let scroll = view?.enclosingScrollView, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let insets = clip.contentInsets
        let current = clip.bounds.origin.y
        let lowest = -insets.top
        let highest = max(lowest, document.frame.height - height + insets.bottom - clip.bounds.height)
        let target = min(current, highest)
        guard current - target > 0.5 else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: target))
        }
        scroll.reflectScrolledClipView(clip)
    }
}

private struct ScrollProbeView: NSViewRepresentable {
    let probe: ScrollProbe

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        probe.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        probe.view = view
    }
}

/// A section title in the style of the native sidebar's section headers.
private struct SectionTitle: View {
    let text: LocalizedStringKey

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The title of a group of channels inside a radio's section (e.g. "Decades").
private struct GroupTitle: View {
    static let height: CGFloat = 24
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 6)
            .padding(.top, 4)
            .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The header of a radio's section: its name, channel count and a chevron. Clicking it
/// opens or closes the section.
private struct SourceHeader: View {
    let source: RadioSource
    let count: Int
    let isExpanded: Bool
    let isSearching: Bool
    let toggle: () -> Void

    static func id(_ source: RadioSource) -> String { "header|\(source.id)" }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Text(source.name)
                Spacer(minLength: 4)
                Text("\(count)").monospacedDigit().foregroundStyle(.tertiary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .opacity(isSearching ? 0 : 1)
                    .frame(width: 10)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isSearching ? source.name
              : (isExpanded ? String(localized: "Hide \(source.name)", comment: "Tooltip of a radio's section header")
                            : String(localized: "Show \(source.name)", comment: "Tooltip of a radio's section header")))
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

struct StationRow: View {
    @EnvironmentObject private var store: RadioStore
    @Environment(\.controlActiveState) private var activeState
    let channel: Channel
    let isSelected: Bool
    let activate: () -> Void
    @State private var isHovering = false

    var body: some View {
        let isFavorite = store.favorites.contains(channel.id)
        // Like the native sidebar: accent colored in the key window, grey otherwise.
        let emphasized = isSelected && activeState == .key
        let secondary = emphasized ? AnyShapeStyle(Color.white.opacity(0.75)) : AnyShapeStyle(.secondary)

        HStack(spacing: 9) {
            HStack(spacing: 9) {
                StationIcon(channel: channel, size: 28)
                Text(channel.title).lineLimit(1)
                Spacer(minLength: 4)
                if isSelected {
                    PlayingIndicator(player: store.player, style: secondary)
                }
            }
            .contentShape(Rectangle())
            // Kept off the star button so favoriting doesn't start playback.
            .onTapGesture(perform: activate)
            Button {
                store.toggleFavorite(channel)
            } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .foregroundStyle(isFavorite ? AnyShapeStyle(Color.yellow) : secondary)
            }
            .buttonStyle(.plain)
            .opacity(isFavorite || isHovering ? 1 : 0)
            .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
        }
        .foregroundStyle(emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .frame(height: SidebarView.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected
                      ? (emphasized ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.12)))
                      : AnyShapeStyle(Color.primary.opacity(isHovering ? 0.05 : 0)))
                .padding(.vertical, 0.5)
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .help("\(channel.source.name) · \(channel.title)")
        .contextMenu {
            Button(isFavorite ? "Remove from Favorites" : "Add to Favorites") { store.toggleFavorite(channel) }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The waveform on the selected row while it plays. Observes the player on its own, so a
/// player change redraws this one symbol instead of every row.
private struct PlayingIndicator: View {
    @ObservedObject var player: AudioPlayer
    let style: AnyShapeStyle

    var body: some View {
        if player.isPlaying {
            Image(systemName: "waveform")
                .symbolEffect(.variableColor.iterative, options: .repeating)
                .foregroundStyle(style)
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
    /// Shown instead of the placeholder until `url`'s image has loaded (e.g. the station logo
    /// while a song cover downloads).
    var fallbackURL: URL? = nil
    /// The last image this view loaded, with its URL, for when the cache has dropped it.
    @State private var loaded: (url: URL, image: NSImage)?
    @State private var loadedFallback: (url: URL, image: NSImage)?

    var body: some View {
        // Read the cache in the body, so an already-loaded icon is on the first frame.
        let image = url.flatMap { url in ImageCache.shared.cached(url) ?? (loaded?.url == url ? loaded?.image : nil) }
        let fallback = fallbackURL.flatMap { url in
            ImageCache.shared.cached(url) ?? (loadedFallback?.url == url ? loadedFallback?.image : nil)
        }
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
                    .transition(.opacity)
            } else if let fallback {
                Image(nsImage: fallback).resizable().scaledToFill()
                    .transition(.opacity)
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
        .task(id: url) {
            guard image == nil else { return }
            guard let url else {
                // No image of its own: the fallback is all there is to show.
                if fallback == nil, let fallbackURL,
                   let fetchedFallback = await ImageCache.shared.image(for: fallbackURL), !Task.isCancelled {
                    loadedFallback = (fallbackURL, fetchedFallback)
                }
                return
            }
            async let fetched = ImageCache.shared.image(for: url)
            if fallback == nil, let fallbackURL, fallbackURL != url,
               let fetchedFallback = await ImageCache.shared.image(for: fallbackURL), !Task.isCancelled {
                loadedFallback = (fallbackURL, fetchedFallback)
            }
            guard let fetched = await fetched, !Task.isCancelled else { return }
            withAnimation(fallback == nil && loadedFallback == nil ? nil : .easeInOut(duration: 0.25)) {
                loaded = (url, fetched)
            }
        }
    }
}
