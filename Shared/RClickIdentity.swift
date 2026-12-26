// RClick Plus · Added or modified by Zdh129 on 2026-12-26 under GPL-3.0. See NOTICE.md.
import Foundation

/// The host and its Finder extension derive one identity from their build settings.
nonisolated struct RClickIdentity {
    private static let releaseBundleIdentifier = "cn.wflixu.RClick"
    private static let releaseAppGroupIdentifier = "group.cn.wflixu.RClick"
    private static let finderExtensionSuffix = ".FinderSyncExt"

    static let current = Self(
        bundleIdentifier: Bundle.main.bundleIdentifier,
        appGroupIdentifier: Bundle.main.object(forInfoDictionaryKey: "RClickAppGroupIdentifier") as? String
    )

    let appBundleIdentifier: String
    let appGroupIdentifier: String

    init(bundleIdentifier: String?, appGroupIdentifier: String?) {
        let bundleIdentifier = bundleIdentifier ?? Self.releaseBundleIdentifier
        appBundleIdentifier = bundleIdentifier.hasSuffix(Self.finderExtensionSuffix)
            ? String(bundleIdentifier.dropLast(Self.finderExtensionSuffix.count))
            : bundleIdentifier
        self.appGroupIdentifier = appGroupIdentifier ?? Self.releaseAppGroupIdentifier
    }

    var usesReleaseIdentity: Bool {
        appBundleIdentifier == Self.releaseBundleIdentifier
            && appGroupIdentifier == Self.releaseAppGroupIdentifier
    }

    var notificationPrefix: String {
        usesReleaseIdentity ? "RClick" : "\(appBundleIdentifier):\(appGroupIdentifier)"
    }
}

// Local, per-user storage. Both sandboxes have access only to this shared subdirectory.
nonisolated enum LocalStorage {
    static let home: URL = {
        let path = getpwuid(getuid()).flatMap { $0.pointee.pw_dir }.map { String(cString: $0) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: path, isDirectory: true)
    }()
    static let directory: URL? = {
        let url = home.appendingPathComponent("Library/Application Support/RClickLocal", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let info = try FileManager.default.attributesOfItem(atPath: url.path)
            guard info[.type] as? FileAttributeType == .typeDirectory,
                  (info[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  let mode = info[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0 else { return nil }
            return url
        } catch { return nil }
    }()
    static let queue = directory?.appendingPathComponent("transfer-state.txt")
    static let folders = ["Downloads","Pictures","Music","Movies","Documents"]
}

nonisolated struct LocalMenuOptions: Codable, Equatable {
    var transfers = true
    var media = true
    var archives = true
    var tools = true
    var sound = true
    var external = false
    var translations = true
    static func load() -> Self {
        guard let url = LocalStorage.directory?.appendingPathComponent("menu-options.json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
        return decoded
    }
    func save() throws {
        guard let url = LocalStorage.directory?.appendingPathComponent("menu-options.json") else { throw CocoaError(.fileWriteNoPermission) }
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
