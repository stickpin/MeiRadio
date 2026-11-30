import AppKit

/// Decoded images kept in memory, so a row that appears again (a section expanded, a row
/// scrolled back into view) draws its icon on the first frame instead of a placeholder.
/// Downloads go through URLSession, so the enlarged URLCache still keeps them on disk.
@MainActor
final class ImageCache {
    static let shared = ImageCache()

    private let cache = NSCache<NSURL, NSImage>()
    private var inFlight: [URL: Task<NSImage?, Never>] = [:]

    private init() {
        cache.countLimit = 600
    }

    /// The image if it's already loaded. Cheap enough to call from a view's body.
    func cached(_ url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    /// The image, downloading it once no matter how many views ask at the same time.
    func image(for url: URL) async -> NSImage? {
        if let image = cached(url) { return image }
        if let task = inFlight[url] { return await task.value }
        let task = Task<NSImage?, Never> {
            defer { inFlight[url] = nil }
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  let image = NSImage(data: data)
            else { return nil }
            cache.setObject(image, forKey: url as NSURL)
            return image
        }
        inFlight[url] = task
        return await task.value
    }

    /// Starts loading every URL that isn't cached yet, a few at a time.
    func prefetch(_ urls: [URL]) {
        let missing = Array(Set(urls)).filter { cached($0) == nil && inFlight[$0] == nil }
        guard !missing.isEmpty else { return }
        Task {
            await withTaskGroup(of: Void.self) { group in
                var pending = missing[...]
                for _ in 0..<min(6, pending.count) {
                    let url = pending.removeFirst()
                    group.addTask { _ = await self.image(for: url) }
                }
                while await group.next() != nil {
                    if let url = pending.popFirst() {
                        group.addTask { _ = await self.image(for: url) }
                    }
                }
            }
        }
    }
}
