// RClick Plus · Added or modified by Zdh129 on 2026-12-26 under GPL-3.0. See NOTICE.md.
import Foundation

public class Utils {
    public static func isProtectedFolder(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return true }
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        let home = LocalStorage.home
        let protected = ["/", "/private", "/Volumes", "/opt", home.path] +
            ["Library","Desktop","Documents","Downloads","Pictures","Music","Movies","Public","Applications"].map { home.appendingPathComponent($0).path }
        return protected.contains(normalized) || Constants.protectedDirs.contains { URL(fileURLWithPath: $0).standardizedFileURL.path == normalized }
    }
    // MARK: 
    public static func getRealHomeDir() -> String {
        let fullPath = NSHomeDirectory()
        let components = fullPath.components(separatedBy: "/")
        let limitedComponents = Array(components.prefix(3))  // 取前3个是因为第一个是空字符串（路径以/开头）
        return limitedComponents.joined(separator: "/")
    }
}
