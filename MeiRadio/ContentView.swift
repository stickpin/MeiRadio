import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: RadioStore
    @AppStorage("keepWindowOnTop") private var keepOnTop = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
                // The station list is always shown, like the sidebar in Music.
                .toolbar(removing: .sidebarToggle)
                .background(FixedSidebar(minWidth: 220, maxWidth: 340))
        } detail: {
            DetailView()
                .navigationSplitViewColumnWidth(min: 640, ideal: 780)
        }
        .navigationTitle(store.selected.map { "\($0.source.name) · \($0.title)" } ?? "MeiRadio")
        .background(WindowLevelSetter(floating: keepOnTop))
        .background(ViewAnchor(role: .mainWindow))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    PlayerWindows.shared.showMini()
                } label: {
                    Label("Mini Player", systemImage: "pip.enter")
                }
                .help("Mini Player")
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
        .alert("Notifications are off for MeiRadio",
               isPresented: Binding(get: { store.notificationsDenied && !PlayerWindows.shared.isMini },
                                    set: { store.notificationsDenied = $0 })) {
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
            store.loadIfNeeded()
            // Quit in the mini player last time: open in it again. This window stays invisible
            // until then (see ViewAnchor).
            if PlayerWindows.shared.isMini {
                DispatchQueue.main.async { PlayerWindows.shared.showMini(aligned: false) }
            }
        }
    }
}

struct DetailView: View {
    @EnvironmentObject private var store: RadioStore

    var body: some View {
        if let channel = store.selected {
            VStack(spacing: 0) {
                NowPlayingView(channel: channel)
                    .background(ViewAnchor(role: .mainHeader))
                Divider()
                HistoryView()
            }
        } else if store.isLoading {
            ProgressView("Loading stations…")
        } else {
            ContentUnavailableView("Pick a station",
                                   systemImage: "radio",
                                   description: Text("Choose a channel in the sidebar to start listening."))
        }
    }
}

/// Puts the hosting window above other apps' windows when `floating` is on.
struct WindowLevelSetter: NSViewRepresentable {
    let floating: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let level: NSWindow.Level = floating ? .floating : .normal
        // The view has no window yet on first layout, so apply on the next run loop pass too.
        DispatchQueue.main.async { view.window?.level = level }
    }
}

/// Makes the sidebar column impossible to collapse and holds its width between `minWidth` and
/// `maxWidth` while the divider is dragged. SwiftUI's column width minimum isn't enforced
/// during a drag on macOS, so this sets it on the AppKit split view item behind the
/// NavigationSplitView, and puts it back whenever SwiftUI or AppKit changes it.
struct FixedSidebar: NSViewRepresentable {
    let minWidth: CGFloat
    let maxWidth: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        // The view is in the split view only after it's added to the window.
        DispatchQueue.main.async {
            var ancestor = view.superview
            while let current = ancestor, !(current is NSSplitView) { ancestor = current.superview }
            guard let controller = (ancestor as? NSSplitView)?.delegate as? NSSplitViewController,
                  let sidebar = controller.splitViewItems.first else { return }
            coordinator.hold(sidebar, minWidth: minWidth, maxWidth: maxWidth)
        }
    }

    @MainActor
    final class Coordinator {
        private weak var item: NSSplitViewItem?
        private var observations: [NSKeyValueObservation] = []

        func hold(_ item: NSSplitViewItem, minWidth: CGFloat, maxWidth: CGFloat) {
            Self.apply(item, minWidth: minWidth, maxWidth: maxWidth)
            guard item !== self.item else { return }
            self.item = item
            let reapply: (NSSplitViewItem) -> Void = { item in
                DispatchQueue.main.async { Self.apply(item, minWidth: minWidth, maxWidth: maxWidth) }
            }
            observations = [
                item.observe(\.isCollapsed) { item, _ in reapply(item) },
                item.observe(\.canCollapse) { item, _ in reapply(item) },
                item.observe(\.minimumThickness) { item, _ in reapply(item) },
                item.observe(\.maximumThickness) { item, _ in reapply(item) },
            ]
        }

        private static func apply(_ item: NSSplitViewItem, minWidth: CGFloat, maxWidth: CGFloat) {
            if item.canCollapse { item.canCollapse = false }
            if item.isCollapsed { item.isCollapsed = false }   // also undoes a saved hidden state
            if item.minimumThickness != minWidth { item.minimumThickness = minWidth }
            if item.maximumThickness != maxWidth { item.maximumThickness = maxWidth }
        }
    }
}
