import SwiftUI

/// The "App icon" setting. Light and Dark always show that picture; Automatic follows the
/// light or dark appearance of the Mac.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case automatic, light, dark

    static let key = "appIcon"
    var id: Self { self }

    static var current: AppIconChoice {
        UserDefaults.standard.string(forKey: key).flatMap(AppIconChoice.init) ?? .automatic
    }

    var title: LocalizedStringKey {
        switch self {
        case .automatic: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    func image(isDark: Bool) -> ImageResource {
        switch self {
        case .automatic: isDark ? .iconDark : .iconLight
        case .light: .iconLight
        case .dark: .iconDark
        }
    }
}

/// Shows the chosen icon in the Dock, the app switcher, About and the update window while
/// MeiRadio runs. While it is closed, the Dock tile plug-in (DockTile/) shows the same picture in
/// the Dock. The icon in the app bundle stays as it is (changing it would break the code
/// signature), so in Finder macOS chooses between light and dark.
///
/// Automatic sets the picture too: macOS picks a bundle's light or dark icon by its own icon
/// style setting and not by Light or Dark Mode, and before macOS 26 there is only one.
@MainActor
@Observable
final class AppIconController {
    static let shared = AppIconController()

    private(set) var image = NSImage(resource: .iconLight)
    @ObservationIgnored private var observations: [NSObjectProtocol] = []
    @ObservationIgnored private var appearance: NSKeyValueObservation?
    @ObservationIgnored private var shown: ImageResource?
    @ObservationIgnored private var announced = AppIconChoice.current

    func start() {
        apply()
        observations = [NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppIconController.shared.apply() }
        }]
        appearance = NSApp.observe(\.effectiveAppearance) { _, _ in
            DispatchQueue.main.async { AppIconController.shared.apply() }
        }
    }

    private func apply() {
        announceChoice()
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let resource = AppIconChoice.current.image(isDark: isDark)
        guard resource != shown else { return }
        shown = resource
        image = NSImage(resource: resource)
        NSApp.applicationIconImage = image
    }

    /// Tells the Dock tile plug-in about a new choice. It follows Light and Dark Mode by itself.
    private func announceChoice() {
        let choice = AppIconChoice.current
        guard choice != announced else { return }
        announced = choice
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)   // it reads the saved setting
        DistributedNotificationCenter.default().postNotificationName(
            .init("local.meiradio.MeiRadio.appIconChanged"), object: nil, userInfo: nil, deliverImmediately: true)
    }
}

/// MeiRadio > Settings… (⌘,).
struct SettingsView: View {
    @AppStorage("keepWindowOnTop") private var keepOnTop = false
    @AppStorage(AppIconChoice.key) private var icon = AppIconChoice.automatic
    @AppStorage(Updater.automaticKey) private var checkForUpdates = true

    var body: some View {
        Form {
            Section {
                AppIconPicker(selection: $icon)
            } header: {
                Text("App Icon")
            } footer: {
                Text("Automatic follows the light or dark appearance of your Mac. In Finder, macOS chooses the icon.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                Toggle("Check for Updates Automatically", isOn: $checkForUpdates)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        // The player floats with "Keep Window on Top": so does this window, or it would open behind it.
        .background(WindowLevelSetter(floating: keepOnTop))
        .background(ViewAnchor(role: .settingsWindow))
    }
}

/// The three icons side by side: click one, or use the arrow keys. The row has the keyboard focus
/// when the window opens, but shows the focus ring only once the keyboard is used.
private struct AppIconPicker: View {
    @Binding var selection: AppIconChoice
    @FocusState private var isFocused: Bool
    @State private var usesKeyboard = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppIconChoice.allCases) { choice in
                Button {
                    selection = choice
                    usesKeyboard = false
                } label: {
                    AppIconOption(choice: choice, isSelected: choice == selection)
                }
                .buttonStyle(.plain)
                .focusable(false)   // the row takes the keyboard focus, like a radio group
                .accessibilityLabel(Text(choice.title))
                .accessibilityAddTraits(choice == selection ? .isSelected : [])
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 6)
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .focusable(interactions: .edit)
        .focused($isFocused)
        .focusEffectDisabled()
        .overlay {
            if isFocused && usesKeyboard {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
            }
        }
        .onChange(of: isFocused) { wasFocused, _ in
            if wasFocused { usesKeyboard = true }   // left with Tab: show the ring on the way back
        }
        .onMoveCommand { direction in
            usesKeyboard = true
            switch direction {
            case .left: move(-1)
            case .right: move(1)
            default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("App Icon"))
    }

    private func move(_ step: Int) {
        let all = AppIconChoice.allCases
        guard let index = all.firstIndex(of: selection), all.indices.contains(index + step) else { return }
        selection = all[index + step]
    }
}

private struct AppIconOption: View {
    let choice: AppIconChoice
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 6) {
            picture
                .frame(width: 80, height: 80)
                .padding(4)
                .background(isSelected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 16))
                .overlay {
                    if isSelected { RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor, lineWidth: 2.5) }
                }
            Text(choice.title)
                .fontWeight(isSelected ? .semibold : .regular)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var picture: some View {
        switch choice {
        case .light: Image(.iconLight).resizable()
        case .dark: Image(.iconDark).resizable()
        case .automatic:
            // Left half light, right half dark.
            Image(.iconLight).resizable()
                .overlay {
                    Image(.iconDark).resizable()
                        .mask { HStack(spacing: 0) { Color.clear; Color.black } }
                }
        }
    }
}
