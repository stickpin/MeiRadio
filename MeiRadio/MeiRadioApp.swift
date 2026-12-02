import SwiftUI
import UserNotifications

@main
struct MeiRadioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = RadioStore()
    @AppStorage("keepWindowOnTop") private var keepOnTop = false

    init() {
        // Station icons and covers are downloaded through URLSession.shared (see ImageCache),
        // which keeps them in this cache between launches.
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 256 << 20)
    }

    var body: some Scene {
        Window("MeiRadio", id: "main") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1080, height: 700)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About MeiRadio") { AboutPanel.show(aboveOtherApps: keepOnTop) }
            }
            CommandGroup(replacing: .printItem) {}
            // The station list is always shown, so no View > Show/Hide Sidebar (or ⌃⌘S).
            CommandGroup(replacing: .sidebar) {}
            CommandGroup(before: .windowArrangement) {
                Toggle("Keep Window on Top", isOn: $keepOnTop)
                Divider()
            }
            PlaybackCommands(store: store, player: store.player)
        }
    }
}

struct PlaybackCommands: Commands {
    @ObservedObject var store: RadioStore
    @ObservedObject var player: AudioPlayer

    var body: some Commands {
        CommandMenu("Playback") {
            Button(player.isPlaying ? "Pause" : "Play") { store.togglePlay() }
                .keyboardShortcut("p")
                .disabled(store.selected == nil)
            Button("Next Station") { store.step(1) }
                .keyboardShortcut("]")
            Button("Previous Station") { store.step(-1) }
                .keyboardShortcut("[")
            Divider()
            Button(store.isSelectedFavorite ? "Remove from Favorites" : "Add to Favorites") {
                if let channel = store.selected { store.toggleFavorite(channel) }
            }
            .keyboardShortcut("d")
            .disabled(store.selected == nil)
            Toggle("Notify When the Song Changes", isOn: $store.notificationsEnabled)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    // Show song-change banners even while MeiRadio is the active app.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}

/// The standard About window, showing only "Version x.y.z" (no build number in brackets).
enum AboutPanel {
    private static weak var window: NSWindow?

    static func show(aboveOtherApps: Bool) {
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        // An empty build version hides the "(…)" after the version.
        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: version, .version: ""])
        if window == nil {
            window = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) }
        }
        // With "Keep Window on Top" on, the player floats; float the About window too,
        // or it opens hidden behind the player.
        window?.level = aboveOtherApps ? .floating : .normal
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
