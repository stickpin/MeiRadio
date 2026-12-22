import AppKit
import Observation
import SwiftUI

/// Looks for a newer MeiRadio on the update server, and installs it when the user agrees.
@MainActor
@Observable
final class Updater: NSObject, NSWindowDelegate {
    static let shared = Updater()

    /// Updates aren't signed, so they may only come from here, over HTTPS.
    private static let releaseServer = URL(string: "https://meiapps.s3.eu-central-1.amazonaws.com/meiradio/")!

    #if DEBUG
    // Debug builds only: `-updateServer <url>` tests against a local server.
    static let server = UserDefaults.standard.string(forKey: "updateServer").flatMap(URL.init) ?? releaseServer
    #else
    static let server = releaseServer
    #endif

    static let automaticKey = "checkForUpdatesAutomatically"
    private static let lastCheckKey = "lastUpdateCheck"
    private static let skippedKey = "skippedUpdate"

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(UpdateInfo)
        case downloading(UpdateInfo, Double)
        case ready(UpdateInfo, app: URL)
        case failed(String)
    }

    private(set) var phase = Phase.idle
    @ObservationIgnored private var download: Task<Void, Never>?
    @ObservationIgnored private(set) var window: NSWindow?

    nonisolated static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .ready: return true
        default: return false
        }
    }

    // MARK: - Checking

    /// Looks once a day for as long as MeiRadio runs: it often stays open for days.
    func startBackgroundChecks() {
        Task {
            while true {
                await checkInBackground()
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    /// Once a day, and only speaks up when there is something new.
    private func checkInBackground() async {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Self.automaticKey) as? Bool ?? true, !isBusy else { return }
        if let last = defaults.object(forKey: Self.lastCheckKey) as? Date,
           abs(last.timeIntervalSinceNow) < 24 * 60 * 60 { return }
        guard let info = try? await newest(), !isBusy,
              UpdateInfo.isVersion(info.version, newerThan: Self.currentVersion),
              info.version != defaults.string(forKey: Self.skippedKey) else { return }
        phase = .available(info)
        showWindow(activating: false)
    }

    /// From the menu: always shows an answer.
    func check() {
        guard !isBusy else { return showWindow() }
        phase = .checking
        showWindow()
        Task {
            let result: Phase
            do {
                let info = try await newest()
                result = UpdateInfo.isVersion(info.version, newerThan: Self.currentVersion) ? .available(info) : .upToDate
            } catch {
                result = .failed(error.localizedDescription)
            }
            if phase == .checking { phase = result }   // not cancelled meanwhile
        }
    }

    private func newest() async throws -> UpdateInfo {
        let request = URLRequest(url: Self.server.appendingPathComponent(UpdateInfo.fileName),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request, delegate: SameServer())
        try Self.checkStatus(response)
        let info = try UpdateInfo.read(data, app: Bundle.main.bundleIdentifier)
        UserDefaults.standard.set(Date.now, forKey: Self.lastCheckKey)
        return info
    }

    /// S3 answers 403 for a file that does not exist.
    private static func checkStatus(_ response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode, status != 200 else { return }
        throw status == 403 || status == 404 ? UpdateError.notPublished : UpdateError.server(status)
    }

    func skip(_ info: UpdateInfo) {
        UserDefaults.standard.set(info.version, forKey: Self.skippedKey)
        dismiss()
    }

    func dismiss() {
        download?.cancel()
        download = nil
        if case .ready(_, let app) = phase { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        phase = .idle
        window?.orderOut(nil)
    }

    // MARK: - Installing

    func startDownload(_ info: UpdateInfo) {
        do {
            try Self.checkCanInstall(info)
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }
        phase = .downloading(info, 0)
        download = Task {
            do {
                let app = try await fetch(info)
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: app.deletingLastPathComponent())
                    return
                }
                phase = .ready(info, app: app)
                install()
            } catch {
                if !Task.isCancelled { phase = .failed(error.localizedDescription) }
            }
        }
    }

    private static func checkCanInstall(_ info: UpdateInfo) throws {
        let parts = info.minimumSystem.split(separator: ".").map { Int($0) ?? 0 }
        let minimum = OperatingSystemVersion(majorVersion: parts.first ?? 0, minorVersion: parts.count > 1 ? parts[1] : 0,
                                             patchVersion: parts.count > 2 ? parts[2] : 0)
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(minimum) else {
            throw UpdateError.notInstallable(String(localized: "MeiRadio \(info.version) needs macOS \(info.minimumSystem) or later."))
        }
        let app = Bundle.main.bundleURL
        guard !app.path.contains("/AppTranslocation/"),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw UpdateError.notInstallable(String(localized: "MeiRadio cannot replace itself in this folder. Move it to your Applications folder, open it from there and try again."))
        }
    }

    /// Downloads, checks and unpacks the update next to the installed app.
    private func fetch(_ info: UpdateInfo) async throws -> URL {
        let progress = DownloadProgress { part in
            Task { @MainActor in
                if case .downloading(let current, _) = self.phase, current == info { self.phase = .downloading(info, part) }
            }
        }
        let request = URLRequest(url: Self.server.appendingPathComponent(info.file), cachePolicy: .reloadIgnoringLocalCacheData)
        let (file, response) = try await URLSession.shared.download(for: request, delegate: progress)
        defer { try? FileManager.default.removeItem(at: file) }
        do { try Self.checkStatus(response) } catch UpdateError.notPublished { throw UpdateError.missingFile(info.file) }
        // On the same volume as the app, so that replacing it is a single step.
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: Bundle.main.bundleURL, create: true)
        do {
            return try await Task.detached { try Self.unpack(file, info, into: folder) }.value
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    nonisolated private static func unpack(_ file: URL, _ info: UpdateInfo, into folder: URL) throws -> URL {
        try info.check(file)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", file.path, folder.path]
        try unzip.run()
        unzip.waitUntilExit()
        let app = folder.appendingPathComponent("MeiRadio.app")
        // Read directly: Bundle keeps what it read before for a path.
        let plist = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard unzip.terminationStatus == 0,
              plist?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              plist?["CFBundleShortVersionString"] as? String == info.version else { throw UpdateError.wrongApp }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), nil) == errSecSuccess
        else { throw UpdateError.wrongApp }
        return app
    }

    /// Swaps the app and opens the new one. It opens in the same mode (full or mini player),
    /// which is saved whenever it changes.
    func install() {
        guard case .ready(_, let new) = phase else { return }
        showWindow()
        guard !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else {
            return Self.tell(String(localized: "Close the open dialog first."),
                             String(localized: "Then choose Install and Reopen again."))
        }
        let app = Bundle.main.bundleURL
        do {
            _ = try FileManager.default.replaceItemAt(app, withItemAt: new)
        } catch {
            phase = .failed(String(localized: "MeiRadio could not be replaced: \(error.localizedDescription)"))
            return
        }
        try? FileManager.default.removeItem(at: new.deletingLastPathComponent())
        // Waits until this copy has quit, then opens the new one.
        let reopen = Process()
        reopen.executableURL = URL(fileURLWithPath: "/bin/sh")
        reopen.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open \"$2\"",
                            "sh", String(ProcessInfo.processInfo.processIdentifier), app.path]
        try? reopen.run()
        NSApp.terminate(nil)
    }

    private static func tell(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    // MARK: - Window

    /// `activating`: bring MeiRadio to the front too. A background check doesn't, so the window
    /// never takes over the keyboard while the user works in another app.
    private func showWindow(activating: Bool = true) {
        if window == nil {
            let new = NSWindow(contentViewController: NSHostingController(rootView: UpdateView(updater: self)))
            new.title = String(localized: "Software Update")
            new.styleMask = [.titled, .closable]
            new.isReleasedWhenClosed = false
            new.isRestorable = false
            new.delegate = self
            new.center()
            window = new
            // Closing the full player quits MeiRadio, also while this window is open.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
                let closing = (note.object as? NSWindow).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    guard let main = PlayerWindows.shared.mainWindow, ObjectIdentifier(main) == closing else { return }
                    Updater.shared.dismiss()
                }
            }
        }
        // With "Keep Window on Top" on, the player floats: so does this window, or it would open behind it.
        window?.level = UserDefaults.standard.bool(forKey: "keepWindowOnTop") ? .floating : .normal
        if activating || NSApp.isActive {
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window?.orderFront(nil)
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    /// The close button does the same as Later or Cancel.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        dismiss()
        return false
    }
}

/// Refuses redirects to another server, or away from HTTPS. The redirect itself is then the
/// answer, which counts as a server error.
private class SameServer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let from = task.originalRequest?.url, to = request.url
        let isSame = from?.scheme == to?.scheme && from?.host == to?.host && from?.port == to?.port
        completionHandler(isSame ? request : nil)
    }
}

/// Reports how much of a download has arrived.
private final class DownloadProgress: SameServer, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in report(progress.fractionCompleted) }
    }
}

struct UpdateView: View {
    let updater: Updater
    @AppStorage("keepWindowOnTop") private var keepOnTop = false

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: AppIconController.shared.image).resizable().frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 10) {
                content
                HStack {
                    Spacer()
                    buttons
                }
                .padding(.top, 6)
            }
        }
        .padding(20)
        .frame(width: 580)   // fits the German buttons
        .fixedSize(horizontal: false, vertical: true)
        .background(WindowLevelSetter(floating: keepOnTop))
    }

    @ViewBuilder
    private var content: some View {
        switch updater.phase {
        case .idle, .checking:
            title("Looking for updates…")
            ProgressView().progressViewStyle(.linear)
        case .upToDate:
            title("MeiRadio is up to date")
            Text("Version \(Updater.currentVersion) is the newest version.").foregroundStyle(.secondary)
        case .available(let info):
            title("MeiRadio \(info.version) is available")
            Text("You have version \(Updater.currentVersion). The download is \(size(info)).").foregroundStyle(.secondary)
            ScrollView {
                Text(verbatim: info.notes).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(10)
            }
            .frame(height: 170)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        case .downloading(let info, let part):
            title("Downloading MeiRadio \(info.version)…")
            ProgressView(value: part)
        case .ready(let info, _):
            title("MeiRadio \(info.version) is ready to install")
            Text("MeiRadio closes and opens again.").foregroundStyle(.secondary)
        case .failed(let message):
            title("The update did not work")
            Text(verbatim: message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch updater.phase {
        case .available(let info):
            Button("Skip This Version") { updater.skip(info) }
            Button("Later") { updater.dismiss() }.keyboardShortcut(.cancelAction)
            Button("Install and Reopen") { updater.startDownload(info) }.keyboardShortcut(.defaultAction)
        case .ready:
            Button("Later") { updater.dismiss() }.keyboardShortcut(.cancelAction)
            Button("Install and Reopen") { updater.install() }.keyboardShortcut(.defaultAction)
        case .idle, .checking, .downloading:
            Button("Cancel") { updater.dismiss() }.keyboardShortcut(.cancelAction)
        case .upToDate, .failed:
            Button("OK") { updater.dismiss() }.keyboardShortcut(.defaultAction)
        }
    }

    private func title(_ text: LocalizedStringKey) -> some View { Text(text).font(.headline) }

    private func size(_ info: UpdateInfo) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(info.size), countStyle: .file)
    }
}
