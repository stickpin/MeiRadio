import AppKit

/// Draws MeiRadio's Dock icon while the app is closed, as chosen in Settings > App Icon. The Dock
/// loads this plug-in in a helper process of its own when MeiRadio is kept in the Dock. While
/// MeiRadio runs it sets the same picture itself (see AppIconController in SettingsView.swift).
/// Nothing in the app bundle is changed, so its code signature stays valid.
@objc(MeiRadioDockTilePlugIn)
final class DockTilePlugIn: NSObject, NSDockTilePlugIn {
    // The helper process has preferences of its own, so MeiRadio's are read by name.
    private static let app = "local.meiradio.MeiRadio" as CFString
    /// The same key and values as AppIconChoice in the app.
    private static let key = "appIcon" as CFString
    /// Posted by the app when the setting changes, and by macOS when Light or Dark Mode does.
    private static let changes = ["local.meiradio.MeiRadio.appIconChanged", "AppleInterfaceThemeChangedNotification"]

    private var tile: NSDockTile?

    func setDockTile(_ dockTile: NSDockTile?) {
        let center = DistributedNotificationCenter.default()
        center.removeObserver(self)
        tile = dockTile
        guard dockTile != nil else { return }   // removed from the Dock
        for name in Self.changes {
            center.addObserver(self, selector: #selector(update), name: .init(name), object: nil,
                               suspensionBehavior: .deliverImmediately)
        }
        update()
    }

    @objc private func update() {
        // Without a picture the Dock keeps showing the icon macOS chooses.
        guard let tile, let image = Bundle(for: Self.self).image(forResource: isDark ? "IconDark" : "IconLight") else { return }
        let view = NSImageView(frame: NSRect(origin: .zero, size: tile.size))
        view.imageScaling = .scaleProportionallyUpOrDown
        view.image = image
        tile.contentView = view
        tile.display()
    }

    private var isDark: Bool {
        CFPreferencesAppSynchronize(Self.app)
        switch CFPreferencesCopyAppValue(Self.key, Self.app) as? String {
        case "light": return false
        case "dark": return true
        default:   // Automatic, also when nothing is set
            CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
            return CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication) as? String == "Dark"
        }
    }
}
