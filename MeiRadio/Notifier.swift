import Foundation
import UserNotifications

enum Notifier {
    static func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func post(song: Song, channel: Channel) {
        let body = song.artist.isEmpty
            ? "\(channel.source.name) · \(channel.title)"
            : "\(song.artist) · \(channel.source.name) \(channel.title)"
        let title = song.title
        let artURL = song.artURL
        Task {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            if let artURL, let attachment = await attachment(from: artURL) {
                content.attachments = [attachment]
            }
            // Same identifier each time, so a new song replaces the previous banner.
            let request = UNNotificationRequest(identifier: "now-playing", content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    private static func attachment(from url: URL) async -> UNNotificationAttachment? {
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(url.pathExtension.isEmpty ? "jpg" : url.pathExtension)
        do {
            try data.write(to: file)
            return try UNNotificationAttachment(identifier: "cover", url: file)
        } catch {
            return nil
        }
    }
}
