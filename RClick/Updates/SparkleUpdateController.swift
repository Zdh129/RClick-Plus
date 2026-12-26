// RClick Plus · Added or modified by Zdh129 on 2026-12-26 under GPL-3.0. See NOTICE.md.
import AppKit
import Combine
@MainActor
final class UpdateController: ObservableObject {
    @Published private(set) var canCheckForUpdates = true
    func start() {}
    func checkForUpdates() {
        let alert = NSAlert()
        alert.messageText = "RClick Plus"
        alert.informativeText = "基于开源 RClick 2.4.0。请在“关于”中手动下载更新。仅支持 Apple 芯片 Mac 和 macOS 15.6 及以上版本。"
        alert.runModal()
    }
}
