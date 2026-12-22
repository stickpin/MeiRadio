import AppKit
import OSLog
import SwiftUI

/// Switches between the full player window and the mini player. Only one of them is shown at a
/// time. The mini player is the full player's now-playing header on its own, and a switch keeps
/// that header in the same place on screen: the mini player opens exactly over the header and the
/// rest of the full player fades away; expanding puts the full player's header back where the
/// mini player is and fades the rest in. The mode is saved, so MeiRadio reopens in the mini
/// player if it quit in it.
@MainActor
final class PlayerWindows {
    static let shared = PlayerWindows()
    static let miniModeKey = "miniMode"
    static let miniWidthKey = "miniPlayerWidth"
    private static let fadeDuration: TimeInterval = 0.25
    private static let log = Logger(subsystem: "local.meiradio.MeiRadio", category: "windows")

    private var openWindow: OpenWindowAction?
    private var dismissWindow: DismissWindowAction?
    /// True while one window is swapped for the other.
    private(set) var isSwitching = false
    /// Whether SwiftUI has the mini player's window open (it may be ordered out). Closed only by
    /// its close button or ⌘W; switching orders it out, so it's reused and never restored by
    /// SwiftUI at a saved position.
    private(set) var isMiniOpen = false

    /// The full player's window and the mini player's. Both are only ordered out when the other
    /// one shows, so they keep their state and come back as they were.
    weak var mainWindow: NSWindow?
    weak var miniWindow: NSWindow?
    /// The Settings window, once it has been opened.
    weak var settingsWindow: NSWindow?
    /// The full player's now-playing header, to line the mini player up with it.
    weak var mainHeader: NSView?

    var isMini: Bool {
        get { UserDefaults.standard.bool(forKey: Self.miniModeKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.miniModeKey) }
    }

    private var keepOnTop: Bool { UserDefaults.standard.bool(forKey: "keepWindowOnTop") }
    private var level: NSWindow.Level { keepOnTop ? .floating : .normal }

    /// Both windows hand over their window actions when they appear, so the menu command and
    /// the app delegate can switch windows too.
    func register(open: OpenWindowAction, dismiss: DismissWindowAction) {
        openWindow = open
        dismissWindow = dismiss
    }

    // MARK: To the mini player

    /// `aligned`: put the mini player exactly over the full player's header and fade the full
    /// player out. Without it (launching into mini mode) the mini player opens where it was last.
    func showMini(aligned: Bool = true) {
        guard !isSwitching else { return }
        let target = aligned ? headerTopLeft() : nil
        if aligned, let header = mainHeader.flatMap(Self.screenRect) {
            UserDefaults.standard.set(Double(header.width), forKey: Self.miniWidthKey)
        }
        if isMiniOpen, let mini = miniWindow {
            isMini = true
            isSwitching = true
            presentMini(mini, at: target, fadeMain: aligned)
            return
        }
        guard let openWindow else { return }
        isMini = true
        isSwitching = true
        openWindow(id: "mini")
        whenReady({ self.miniWindow.flatMap { $0.isVisible ? $0 : nil } }) { [weak self] mini in
            guard let self else { return }
            if let mini {
                self.presentMini(mini, at: target, fadeMain: aligned)
            } else {
                self.miniWindow?.alphaValue = 1
                self.mainWindow?.orderOut(nil)
                self.isSwitching = false
            }
        }
    }

    private func presentMini(_ mini: NSWindow, at target: NSPoint?, fadeMain: Bool) {
        mini.level = level
        if let target { Self.place(mini, contentTopLeft: target, clamp: false, measure: Self.miniContentRect) }
        mini.alphaValue = 1
        mini.makeKeyAndOrderFront(nil)
        // Showing a window can move it back to a saved frame on the next pass: line it up again
        // then, before the full player fades.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let target { Self.place(mini, contentTopLeft: target, clamp: false, measure: Self.miniContentRect) }
            guard let main = self.mainWindow, main.isVisible else { self.isSwitching = false; return }
            guard fadeMain else {
                main.orderOut(nil)
                main.alphaValue = 1
                self.isSwitching = false
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.fadeDuration
                main.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    main.orderOut(nil)
                    main.alphaValue = 1
                    self?.isSwitching = false
                    self?.logPositions("to mini")
                }
            }
        }
    }

    // MARK: To the full player

    /// Brings the full player to the front, from the mini player or from behind another window.
    func showMain() {
        if isMini { showFull() } else { mainWindow?.makeKeyAndOrderFront(nil) }
    }

    func showFull() {
        guard isMini, !isSwitching else { return }
        isMini = false
        isSwitching = true
        let target = miniWindow.map(Self.miniContentRect).map(Self.topLeft)
        if let main = mainWindow {
            reveal(main, at: target)
        } else {
            // The full player's window was never made (e.g. only the mini player was restored).
            openWindow?(id: "main")
            whenReady({ self.mainWindow }) { [weak self] main in
                guard let self else { return }
                if let main { self.reveal(main, at: target) } else { self.hideMini() }
            }
        }
    }

    private func reveal(_ main: NSWindow, at target: NSPoint?) {
        let place = { [weak self] in
            guard let target, let header = self?.mainHeader, header.window === main else { return }
            Self.place(main, contentTopLeft: target, clamp: true) { _ in Self.screenRect(of: header) ?? .zero }
        }
        main.alphaValue = 0
        main.level = level
        place()
        main.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in
            place()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.fadeDuration
                main.animator().alphaValue = 1
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    self?.hideMini()
                    self?.logPositions("to full")
                }
            }
        }
    }

    private func hideMini() {
        mainWindow?.alphaValue = 1
        miniWindow?.orderOut(nil)
        miniWindow?.alphaValue = 1
        isSwitching = false
    }

    func miniPlayerDidAppear() { isMiniOpen = true }

    /// The mini player closed (its close button or ⌘W): back to the full player, playback goes on.
    func miniPlayerDidClose() {
        isMiniOpen = false
        // When SwiftUI opens it again it may reuse this window: keep it invisible until placed.
        miniWindow?.alphaValue = 0
        guard isMini, !isSwitching else { return }
        DispatchQueue.main.async { [weak self] in self?.showFull() }
    }

    /// Asked by the app delegate when the last window has closed. Closing the full player quits
    /// as always; closing the mini player goes back to the full player.
    func shouldQuitAfterLastWindowClosed() -> Bool {
        if isSwitching { return false }
        if isMini {
            DispatchQueue.main.async { [weak self] in self?.showFull() }
            return false
        }
        return true
    }

    // MARK: Geometry

    private func headerTopLeft() -> NSPoint? {
        guard let header = mainHeader, header.window === mainWindow, mainWindow?.isVisible == true else { return nil }
        return Self.screenRect(of: header).map(Self.topLeft)
    }

    private static func screenRect(of view: NSView) -> NSRect? {
        guard let window = view.window else { return nil }
        window.layoutIfNeeded()
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    /// The mini player's content (the header), in screen coordinates: the window below its title bar.
    private static func miniContentRect(_ window: NSWindow) -> NSRect {
        window.convertToScreen(window.contentLayoutRect)
    }

    private static func topLeft(_ rect: NSRect) -> NSPoint { NSPoint(x: rect.minX, y: rect.maxY) }

    /// Moves `window` so that the top-left corner of what `measure` returns lands on `point`.
    /// With `clamp` (the full player, which is bigger than the mini player) it's shifted as little
    /// as needed to keep it inside the screen's visible area. The mini player always goes exactly
    /// where the header was.
    private static func place(_ window: NSWindow, contentTopLeft point: NSPoint, clamp: Bool,
                              measure: (NSWindow) -> NSRect) {
        let current = measure(window)
        guard current != .zero else { return }
        var frame = window.frame
        frame.origin.x += point.x - current.minX
        frame.origin.y += point.y - current.maxY
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? window.screen ?? NSScreen.main
        if clamp, let visible = screen?.visibleFrame {
            frame.origin.x = min(max(frame.origin.x, visible.minX), max(visible.maxX - frame.width, visible.minX))
            frame.origin.y = min(max(frame.origin.y, visible.minY), max(visible.maxY - frame.height, visible.minY))
        }
        if frame.origin != window.frame.origin { window.setFrameOrigin(frame.origin) }
    }

    /// Logs where the header and the mini player's content are, to check they line up.
    private func logPositions(_ step: String) {
        func describe(_ rect: NSRect?) -> String {
            rect.map { "\($0.minX),\($0.maxY) \($0.width)x\($0.height)" } ?? "-"
        }
        let text = "\(step): header \(describe(mainHeader.flatMap(Self.screenRect)))"
            + " mini \(describe(miniWindow.map(Self.miniContentRect)))"
        Self.log.info("\(text, privacy: .public)")
    }

    /// Runs `body` once `value` is there (a window SwiftUI is still making), or after ~0.5 s with nil.
    private func whenReady<T>(_ value: @escaping () -> T?, attempt: Int = 0, _ body: @escaping (T?) -> Void) {
        if let found = value() { body(found); return }
        guard attempt < 30 else { body(nil); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            self?.whenReady(value, attempt: attempt + 1, body)
        }
    }
}

/// The mini player: exactly the full player's now-playing header, at its natural size.
struct MiniPlayerView: View {
    @EnvironmentObject private var store: RadioStore
    @AppStorage("keepWindowOnTop") private var keepOnTop = false
    @AppStorage(PlayerWindows.miniWidthKey) private var headerWidth = Double(MiniPlayerView.width)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    /// The header's natural width: padding, artwork, spacing, progress bar width, padding.
    static let width: CGFloat = 22 + 160 + 22 + 420 + 22
    /// Its natural height (also while the stations load, so the window never changes height).
    static let height: CGFloat = 216

    /// The full player shows this alert while it's visible; the mini player while it is.
    private var notificationsDenied: Binding<Bool> {
        Binding(get: { store.notificationsDenied && PlayerWindows.shared.isMini },
                set: { store.notificationsDenied = $0 })
    }

    var body: some View {
        Group {
            if let channel = store.selected {
                NowPlayingView(channel: channel)
            } else if let error = store.loadError, !store.isLoading {
                VStack(spacing: 6) {
                    Text("Couldn't load the stations").font(.headline)
                    Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Button("Try Again") { Task { await store.load() } }
                }
                .padding(.horizontal, 24)
            } else if store.isLoading || store.channels.isEmpty {
                ProgressView("Loading stations…")
            } else {
                Text("Pick a station in the full player.")
                    .foregroundStyle(.secondary)
            }
        }
        // As wide as the full player's header was (narrower than its natural width when the
        // full player is at its smallest), so everything stays exactly in place.
        .frame(width: min(max(CGFloat(headerWidth), 500), Self.width))
        .frame(minHeight: Self.height, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background(ViewAnchor(role: .miniWindow))
        .background(WindowLevelSetter(floating: keepOnTop))
        .toolbar {
            // Without a title, the items would sit at the left, next to the traffic lights: a
            // flexible space puts them at the right end, like in the full player.
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.flexible)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    PlayerWindows.shared.showFull()
                } label: {
                    Label("Full Player", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .help("Switch to the full player")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    keepOnTop.toggle()
                } label: {
                    Label(keepOnTop ? "Keep on Top On" : "Keep on Top Off",
                          systemImage: keepOnTop ? "pin.fill" : "pin")
                }
                .help(keepOnTop ? "The window stays on top of other apps" : "Keep the window on top of other apps")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.notificationsEnabled.toggle()
                } label: {
                    Label(store.notificationsEnabled ? "Notifications On" : "Notifications Off",
                          systemImage: store.notificationsEnabled ? "bell.fill" : "bell.slash")
                }
                .help(store.notificationsEnabled
                      ? "Song-change notifications are on"
                      : "Turn on notifications when the song changes")
            }
        }
        // As in the full player: turning notifications on when macOS doesn't allow them.
        .alert("Notifications are off for MeiRadio", isPresented: notificationsDenied) {
            Button("Open System Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text("Allow notifications for MeiRadio in System Settings to get an alert when the song changes.")
        }
        .onAppear {
            PlayerWindows.shared.register(open: openWindow, dismiss: dismissWindow)
            PlayerWindows.shared.miniPlayerDidAppear()
            store.loadIfNeeded()
        }
        .onDisappear { PlayerWindows.shared.miniPlayerDidClose() }
    }
}

/// Registers a view with `PlayerWindows`, and sets up the window it's in: the full player's
/// header and window, or the mini player's window (transparent title bar, no zoom or full
/// screen, saved position, invisible until it's lined up with the full player's header), or the
/// Settings window.
struct ViewAnchor: NSViewRepresentable {
    enum Role { case mainWindow, mainHeader, miniWindow, settingsWindow }
    let role: Role

    func makeNSView(context: Context) -> NSView { AnchorView(role: role) }
    func updateNSView(_ view: NSView, context: Context) {
        // The header can be rebuilt (e.g. when the first station loads): keep the current one.
        guard role == .mainHeader else { return }
        DispatchQueue.main.async {
            if view.window != nil { PlayerWindows.shared.mainHeader = view }
        }
    }

    final class AnchorView: NSView {
        let role: Role

        init(role: Role) {
            self.role = role
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let windows = PlayerWindows.shared
            guard let window else { return }
            switch role {
            case .mainWindow:
                windows.mainWindow = window
                // Launching into the mini player: keep this window invisible until it's put away.
                if windows.isMini { window.alphaValue = 0 }
            case .mainHeader:
                windows.mainHeader = self
            case .miniWindow:
                windows.miniWindow = window
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.collectionBehavior.remove(.fullScreenPrimary)
                window.collectionBehavior.insert(.fullScreenNone)
                window.standardWindowButton(.zoomButton)?.isEnabled = false
                // Opened for a switch: invisible until it's in place.
                if windows.isSwitching { window.alphaValue = 0 }
            case .settingsWindow:
                windows.settingsWindow = window
            }
        }
    }
}

#if DEBUG
/// Debug builds only: switch, move and close windows from the command line, to test that a
/// switch keeps the header in place, and to test search and updates. `object` of the move notification is "x,y" (window origin).
enum WindowSwitchTestHooks {
    static func install() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: .init("local.meiradio.debug.toggleMini"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let windows = PlayerWindows.shared
                if windows.isMini { windows.showFull() } else { windows.showMini() }
            }
        }
        // Like the close button (or ⌘W) of the window that's shown.
        center.addObserver(forName: .init("local.meiradio.debug.close"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let windows = PlayerWindows.shared
                (windows.isMini ? windows.miniWindow : windows.mainWindow)?.performClose(nil)
            }
        }
        center.addObserver(forName: .init("local.meiradio.debug.minimize"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let windows = PlayerWindows.shared
                (windows.isMini ? windows.miniWindow : windows.mainWindow)?.miniaturize(nil)
            }
        }
        center.addObserver(forName: .init("local.meiradio.debug.move"), object: nil, queue: .main) { note in
            let parts = (note.object as? String)?.split(separator: ",").compactMap { Double($0) } ?? []
            guard parts.count == 2 else { return }
            MainActor.assumeIsolated {
                let windows = PlayerWindows.shared
                let window = windows.isMini ? windows.miniWindow : windows.mainWindow
                window?.setFrameOrigin(NSPoint(x: parts[0], y: parts[1]))
            }
        }
        // Saves the shown window (title bar included) at 2x as a PNG; `object` is the file path.
        center.addObserver(forName: .init("local.meiradio.debug.snapshot"), object: nil, queue: .main) { note in
            guard let path = note.object as? String else { return }
            MainActor.assumeIsolated {
                let windows = PlayerWindows.shared
                guard let window = windows.isMini ? windows.miniWindow : windows.mainWindow,
                      let frameView = window.contentView?.superview else { return }
                let data = windowServerImage(window) ?? snapshot(frameView, cornerRadius: 16)
                try? data?.write(to: URL(fileURLWithPath: path))
            }
        }
        center.addObserver(forName: .init("local.meiradio.debug.snapshotUpdate"), object: nil, queue: .main) { note in
            guard let path = note.object as? String else { return }
            MainActor.assumeIsolated {
                try? Updater.shared.window.flatMap(windowServerImage)?.write(to: URL(fileURLWithPath: path))
            }
        }
        center.addObserver(forName: .init("local.meiradio.debug.snapshotSettings"), object: nil, queue: .main) { note in
            guard let path = note.object as? String else { return }
            MainActor.assumeIsolated {
                try? PlayerWindows.shared.settingsWindow.flatMap(windowServerImage)?.write(to: URL(fileURLWithPath: path))
            }
        }
        // The app icon setting: "automatic", "light" or "dark"; "system" drops our picture, to see
        // what macOS shows by itself. "aqua" and "darkAqua" switch this app's appearance only.
        center.addObserver(forName: .init("local.meiradio.debug.icon"), object: nil, queue: .main) { note in
            guard let value = note.object as? String else { return }
            MainActor.assumeIsolated {
                switch value {
                case "system": NSApp.applicationIconImage = nil
                case "aqua": NSApp.appearance = NSAppearance(named: .aqua)
                case "darkAqua": NSApp.appearance = NSAppearance(named: .darkAqua)
                case "follow": NSApp.appearance = nil
                default: UserDefaults.standard.set(value, forKey: AppIconChoice.key)
                }
            }
        }
        // Saves the picture the Dock is given; `object` is the file path.
        center.addObserver(forName: .init("local.meiradio.debug.snapshotIcon"), object: nil, queue: .main) { note in
            guard let path = note.object as? String else { return }
            MainActor.assumeIsolated {
                let data = NSApp.applicationIconImage.tiffRepresentation
                try? data.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
        }
        // The Settings window: "open" (⌘,), "close" (its close button), "tab", "left" or "right" (keys);
        // "about" shows the About window.
        center.addObserver(forName: .init("local.meiradio.debug.settings"), object: nil, queue: .main) { note in
            let action = note.object as? String
            MainActor.assumeIsolated {
                if action == "about" { AboutPanel.show(aboveOtherApps: UserDefaults.standard.bool(forKey: "keepWindowOnTop")) }
                if action == "close" { PlayerWindows.shared.settingsWindow?.performClose(nil) }
                if action == "open", let menu = NSApp.mainMenu?.items.first?.submenu,
                   let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) { menu.performActionForItem(at: index) }
                let keys: [String: (UInt16, String)] = ["tab": (48, "\t"), "left": (123, "\u{F702}"), "right": (124, "\u{F703}")]
                if let (code, characters) = action.flatMap({ keys[$0] }), let window = PlayerWindows.shared.settingsWindow,
                   let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: characters,
                                                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) { window.sendEvent(event) }
            }
        }
        // The update window's buttons: check, install, skip, later, close.
        center.addObserver(forName: .init("local.meiradio.debug.update"), object: nil, queue: .main) { note in
            let action = note.object as? String
            MainActor.assumeIsolated {
                let updater = Updater.shared
                switch (action, updater.phase) {
                case ("check", _): updater.check()
                case ("install", .available(let info)): updater.startDownload(info)
                case ("skip", .available(let info)): updater.skip(info)
                case ("later", _): updater.dismiss()
                case ("close", _): updater.window?.performClose(nil)
                default: break
                }
            }
        }
        // Presses a key in the shown player window; `object` is "key code,characters[,cmd]".
        center.addObserver(forName: .init("local.meiradio.debug.key"), object: nil, queue: .main) { note in
            let parts = (note.object as? String)?.components(separatedBy: ",") ?? []
            guard parts.count >= 2, let code = UInt16(parts[0]) else { return }
            MainActor.assumeIsolated {
                let windows = PlayerWindows.shared
                let command = parts.count > 2
                guard let window = windows.isMini ? windows.miniWindow : windows.mainWindow,
                      let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? .command : [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                   context: nil, characters: parts[1], charactersIgnoringModifiers: parts[1],
                                                   isARepeat: false, keyCode: code) else { return }
                if command { NSApp.mainMenu?.performKeyEquivalent(with: event) } else { window.sendEvent(event) }
            }
        }
        // Writes the windows, the keyboard focus and the update state to the file `object`.
        center.addObserver(forName: .init("local.meiradio.debug.state"), object: nil, queue: .main) { note in
            guard let path = note.object as? String else { return }
            MainActor.assumeIsolated {
                let windows = PlayerWindows.shared
                func describe(_ window: NSWindow?) -> String {
                    guard let window else { return "none" }
                    let focus = window.firstResponder.map { responder in
                        let owner = (responder as? NSTextView)?.delegate.map { " of \(type(of: $0)) \"\(($0 as? NSControl)?.stringValue ?? "")\"" }
                        return "\(type(of: responder))\(owner ?? "")"
                    } ?? "-"
                    return "visible \(window.isVisible) minimized \(window.isMiniaturized) key \(window.isKeyWindow) level \(window.level.rawValue) focus \(focus)"
                }
                let text = """
                    version \(Updater.currentVersion) mini \(windows.isMini)
                    main \(describe(windows.mainWindow))
                    miniPlayer \(describe(windows.miniWindow))
                    settings \(describe(windows.settingsWindow))
                    icon \(AppIconChoice.current) dark mode \(NSApp.effectiveAppearance.name.rawValue) icon image \(NSApp.applicationIconImage.name() ?? "-")
                    update \(describe(Updater.shared.window))
                    phase \(Updater.shared.phase)
                    menus \(NSApp.mainMenu?.items.compactMap { $0.submenu?.items.map(\.title).joined(separator: " | ") }.joined(separator: " || ") ?? "")

                    """
                try? text.write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
    }

    /// The window as the window server draws it (with its shadow), at the screen's scale.
    /// CGWindowListCreateImage is unavailable to Swift in the current SDK, so it is looked up
    /// at run time; an app may capture its own windows without screen recording permission.
    @MainActor
    private static func windowServerImage(_ window: NSWindow) -> Data? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let handle = dlopen(nil, RTLD_NOW), let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        let capture = unsafeBitCast(symbol, to: Capture.self)
        // kCGWindowListOptionIncludingWindow, kCGWindowImageBestResolution
        guard let image = capture(.null, 1 << 3, UInt32(window.windowNumber), 1 << 3)?.takeRetainedValue() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    @MainActor
    private static func snapshot(_ view: NSView, cornerRadius: CGFloat) -> Data? {
        let size = view.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                                         pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        // Round the corners like the window on screen.
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide,
                                         pixelsHigh: rep.pixelsHigh, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        out.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: cornerRadius, yRadius: cornerRadius).addClip()
        rep.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return out.representation(using: .png, properties: [:])
    }
}
#endif
