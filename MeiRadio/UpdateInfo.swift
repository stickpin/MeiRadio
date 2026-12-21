import CryptoKit
import Foundation

/// `latest.json` on the update server: the newest version and the file to download for it.
/// It isn't signed: what protects it is HTTPS to our own server (see `Updater`).
struct UpdateInfo: Codable, Hashable, Sendable {
    static let fileName = "latest.json"

    /// Bundle identifier of the app the update is for, so another app's update is never used.
    var app: String?
    var version: String
    /// Name of the zip file, next to `latest.json`.
    var file: String
    var size: Int
    /// SHA-256 of the zip file, in hexadecimal.
    var sha256: String
    var minimumSystem: String
    var notes: String

    /// Reads `latest.json` and refuses anything that isn't for the app with this bundle identifier.
    static func read(_ data: Data, app: String?) throws -> UpdateInfo {
        guard let info = try? JSONDecoder().decode(UpdateInfo.self, from: data) else { throw UpdateError.unreadable }
        guard let app, info.app == app else { throw UpdateError.otherApp }
        let fields = [info.version, info.file, info.sha256, info.minimumSystem]
        guard !fields.contains(where: { $0.isEmpty || $0.contains(where: \.isNewline) }),
              !info.file.contains("/"), !info.file.hasPrefix("."), info.size > 0 else { throw UpdateError.unreadable }
        return info
    }

    /// Checks a finished download against the size and hash in `latest.json`.
    func check(_ download: URL) throws {
        let data = try Data(contentsOf: download, options: .mappedIfSafe)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == size, hash == sha256.lowercased() else { throw UpdateError.damagedDownload }
    }

    /// Compares version numbers part by part, so 1.10 is newer than 1.9, and 1.0 equals 1.0.0.
    static func isVersion(_ a: String, newerThan b: String) -> Bool {
        func parts(_ version: String) -> [Int] { version.split(separator: ".").map { Int($0) ?? 0 } }
        let left = parts(a), right = parts(b)
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0, r = index < right.count ? right[index] : 0
            if l != r { return l > r }
        }
        return false
    }
}

enum UpdateError: LocalizedError, Equatable {
    case notPublished
    case missingFile(String)
    case server(Int)
    case unreadable
    case otherApp
    case damagedDownload
    case wrongApp
    case notInstallable(String)

    var errorDescription: String? {
        switch self {
        case .notPublished: return String(localized: "The update server has no update information.")
        case .missingFile(let file): return String(localized: "\(file) is missing on the update server.")
        case .server(let code): return String(localized: "The update server answered with error \(String(code)).")
        case .unreadable: return String(localized: "The update information could not be read.")
        case .otherApp: return String(localized: "The update information is not for MeiRadio, so it was not used.")
        case .damagedDownload: return String(localized: "The download is incomplete or was changed, so it was not used.")
        case .wrongApp: return String(localized: "The download does not contain the expected version of MeiRadio, so it was not used.")
        case .notInstallable(let reason): return reason
        }
    }
}
