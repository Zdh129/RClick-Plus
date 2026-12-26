// RClick Plus · Added or modified by Zdh129 on 2026-12-26 under GPL-3.0. See NOTICE.md.
import AppKit
import Foundation

/// The system delivers only the explicit selection on a private services pasteboard.
@MainActor final class LocalServices: NSObject {
    static let instance = LocalServices()

    @objc func rclickTranslateBaidu(_ source: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        perform("baidu", source, error)
    }
    @objc func rclickTranslateGoogle(_ source: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        perform("google", source, error)
    }
    @objc func rclickQR(_ source: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        perform("qr", source, error)
    }
    private func perform(_ kind: String, _ source: NSPasteboard, _ failure: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = source.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            failure.pointee = "请先选中一段文字。" as NSString
            return
        }
        if kind == "qr" {
            do {
                let png = try LocalTools.qrData(text)
                let item = NSPasteboardItem()
                item.setData(png, forType: .png)
                if let tiff = NSImage(data: png)?.tiffRepresentation { item.setData(tiff, forType: .tiff) }
                NSPasteboard.general.clearContents()
                if !NSPasteboard.general.writeObjects([item]) { failure.pointee = "写入剪贴板失败。" as NSString }
            } catch { failure.pointee = error.localizedDescription as NSString }
        } else {
            guard LocalMenuOptions.load().translations else {
                failure.pointee = "在线翻译已在通用设置中关闭。" as NSString
                return
            }
            guard text.utf8.count < 16000 else { failure.pointee = "请选择较短的文字分段翻译。" as NSString; return }
            // Return to the source application immediately; no network access until confirmation.
            Task { @MainActor in
                do { try LocalExtras.translate(kind, selectedText: text) }
                catch { let a = NSAlert(error: error); NSApp.activate(ignoringOtherApps: true); a.runModal() }
            }
        }
    }
}
