import SwiftUI
import UserNotifications

@main
struct MeiRadioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = RadioStore()
    @AppStorage("keepWindowOnTop") private var keepOnTop = false
    @AppStorage(PlayerWindows.miniModeKey) private var miniMode = false
    @AppStorage(Updater.automaticKey) private var checkForUpdates = true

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
                Button("Check for Updates…") { Updater.shared.check() }
                Toggle("Check for Updates Automatically", isOn: $checkForUpdates)
            }
            CommandGroup(after: .textEditing) {
                Button("Find Station") {
                    PlayerWindows.shared.showMain()
                    store.wantsSearchFocus = true
                }
                .keyboardShortcut("f")
            }
            CommandGroup(replacing: .printItem) {}
            // The station list is always shown, so no View > Show/Hide Sidebar (or ⌃⌘S).
            CommandGroup(replacing: .sidebar) {}
            CommandGroup(before: .windowArrangement) {
                Toggle("Keep Window on Top", isOn: $keepOnTop)
                // SwiftUI may set a menu toggle's binding again with the value it already has,
                // so switch only on a real change.
                Toggle("Mini Player", isOn: Binding(get: { miniMode }, set: { on in
                    guard on != PlayerWindows.shared.isMini else { return }
                    if on { PlayerWindows.shared.showMini() } else { PlayerWindows.shared.showFull() }
                }))
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Divider()
            }
            PlaybackCommands(store: store, player: store.player)
        }

        // The mini player: shown instead of the main window, never together with it.
        Window("Mini Player", id: "mini") {
            MiniPlayerView()
                .environmentObject(store)
        }
        .windowResizability(.contentSize)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))

        Settings {
            SettingsView()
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
    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.removeObject(forKey: "appIcon")   // the App Icon setting of 1.3.3 and 1.3.4
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        Updater.shared.startBackgroundChecks()
        // Closing the full player quits MeiRadio, also while the Settings window is open.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = (note.object as? NSWindow).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                let windows = PlayerWindows.shared
                guard let main = windows.mainWindow, ObjectIdentifier(main) == closing else { return }
                windows.settingsWindow?.close()
            }
        }
        #if DEBUG
        WindowSwitchTestHooks.install()
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing the mini player goes back to the full player instead of quitting.
        PlayerWindows.shared.shouldQuitAfterLastWindowClosed()
    }

    // Show song-change banners even while MeiRadio is the active app.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}

extension NSImage {
    /// MeiRadio's icon as the Dock and Finder show it now, in the style chosen in System Settings.
    static var currentAppIcon: NSImage { NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath) }
}

/// The standard About window, showing only "Version x.y.z" (no build number in brackets),
/// with a thank-you to the stations and links to their websites.
@MainActor
enum AboutPanel {
    private static weak var window: NSWindow?

    private static func credits() -> NSAttributedString {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let base: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: center,
                                                   .foregroundColor: NSColor.labelColor]
        let thanks = String(localized: "Thank you to ENERGY, NOSTALGIE and RADIO BOB! for the music. MeiRadio is an unofficial player; all streams, names and logos belong to the stations.",
                            comment: "About window credits")
        let text = NSMutableAttributedString(string: thanks + "\n\n", attributes: base)
        let order = ["nrj-energy-de", "nrj-nostalgie-de", "radio-bob"]
        let sites = order.compactMap { id in RadioSource.all.first { $0.id == id }?.website }
        for (index, site) in sites.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: "  ·  ", attributes: base)) }
            var host = site.host ?? site.absoluteString
            if host.hasPrefix("www.") { host.removeFirst(4) }
            var link = base
            link[.link] = site
            text.append(NSAttributedString(string: host, attributes: link))
        }
        return text
    }

    static func show(aboveOtherApps: Bool) {
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        // An empty build version hides the "(…)" after the version.
        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: version, .version: "",
                                                      .applicationIcon: NSImage.currentAppIcon,
                                                      .credits: credits()])
        if window == nil {
            window = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) }
        }
        // With "Keep Window on Top" on, the player (full or mini) floats; float the About window too,
        // or it opens hidden behind the player.
        window?.level = aboveOtherApps ? .floating : .normal
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
