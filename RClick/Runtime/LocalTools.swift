// RClick Plus · Added or modified by Zdh129 on 2026-12-26 under GPL-3.0. See NOTICE.md.
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CryptoKit
import Darwin
import ImageIO
import PDFKit
import QuickLookUI
import UniformTypeIdentifiers

/// File operations run with the host's current sandbox grants. No elevated helper.
@MainActor
enum LocalTools {
    nonisolated struct Problem: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func run(id: String, urls: [URL]) async throws -> [URL] {
        var seen = Set<String>()
        let items = urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
        guard let first = items.first, items.allSatisfy(\.isFileURL) else {
            throw Problem("请先选择本机文件或文件夹。")
        }
        if ["wallpaper", "qr", "print"].contains(id), items.count != 1 {
            throw Problem("此操作请只选择一项。")
        }
        do {
            switch id {
            case "info":
                let work = Task.detached(priority: .userInitiated) { try summarize(items) }
                let text = try await withTaskCancellationHandler(operation: {
                    try await work.value
                }, onCancel: { work.cancel() })
                try Task.checkCancellation()
                showInfo(text)
                return []
            case "qr":
                let values = try first.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                let directory = values.isDirectory == true && values.isPackage != true
                    ? first : first.deletingLastPathComponent()
                guard let input = askText() else { return [] }
                return [try writeQR(input, in: directory)]
            case "alias-desktop":
                guard let desktop = try pickDesktop() else { return [] }
                let access = desktop.startAccessingSecurityScopedResource()
                defer { if access { desktop.stopAccessingSecurityScopedResource() } }
                return try apply(items) { try makeAlias($0, in: desktop) }
            case "wallpaper":
                try previewWallpaper(first)
                return []
            case "print":
                try await printFile(first)
                return []
            case "folder-icon", "reset-icon":
                for item in items {
                    let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
                    guard values.isDirectory == true, values.isPackage != true, values.isSymbolicLink != true else {
                        throw Problem("请选择普通文件夹，不能更改 \(item.lastPathComponent) 的图标。")
                    }
                }
                var image: NSImage?
                if id == "folder-icon" {
                    guard let chosen = try pickFolderIcon() else { return [] }
                    image = chosen
                }
                return try apply(items) { item in
                    guard NSWorkspace.shared.setIcon(image, forFile: item.path, options: []) else {
                        throw Problem("无法修改文件夹图标，请检查写入权限。")
                    }
                    return nil
                }
            case "mkdir-name":
                return try apply(items) { try makeDirectory(namedAfter: $0) }
            case "lock", "unlock", "make-writable", "toggle-ext":
                return try apply(items) { try changeAttributes(id, of: $0); return nil }
            default:
                throw Problem("无法识别此项操作。")
            }
        } catch let failure as Problem { throw failure }
        catch is CancellationError { throw CancellationError() }
        catch { throw Problem("操作未完成，请检查文件和文件夹权限。\n\(error.localizedDescription)") }
    }

    /// Continue independent items and make partial completion explicit.
    private static func apply(_ items: [URL], _ change: (URL) throws -> URL?) throws -> [URL] {
        var outputs = [URL](), failures = [String]()
        for item in items {
            do {
                if let output = try change(item) { outputs.append(output) }
            } catch { failures.append("\(item.lastPathComponent) · \(error.localizedDescription)") }
        }
        if !failures.isEmpty {
            let list = failures.prefix(6).joined(separator: "\n")
            throw Problem("已完成 \(items.count - failures.count) 项，失败 \(failures.count) 项。\n\(list)")
        }
        return outputs
    }

    private static func changeAttributes(_ action: String, of url: URL) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { throw Problem("无法读取文件属性。") }
        let type = st.st_mode & mode_t(S_IFMT)
        guard type == mode_t(S_IFREG) || type == mode_t(S_IFDIR) else {
            throw Problem("只允许处理普通文件和目录，不跟随符号链接。")
        }
        var item = URL(fileURLWithPath: url.path)
        var changes = URLResourceValues()
        switch action {
        case "lock", "unlock":
            let lock = action == "lock"
            if (st.st_flags & UInt32(UF_IMMUTABLE) != 0) == lock { return }
            changes.isUserImmutable = lock
            try item.setResourceValues(changes)
            guard lstat(url.path, &st) == 0, (st.st_flags & UInt32(UF_IMMUTABLE) != 0) == lock else {
                throw Problem("此磁盘未能更改用户锁定状态。")
            }
        case "make-writable":
            guard st.st_uid == geteuid() else { throw Problem("仅能修改当前用户拥有的项目。") }
            if st.st_mode & mode_t(S_IWUSR) != 0 { return }
            let mode = st.st_mode & 0o7777 | mode_t(S_IWUSR)
            guard fchmodat(AT_FDCWD, url.path, mode, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw Problem("无法添加所有者写权限，请检查锁定状态和磁盘权限。")
            }
        default:
            guard !url.pathExtension.isEmpty else { throw Problem("没有可切换的扩展名。") }
            let old = try item.resourceValues(forKeys: [.hasHiddenExtensionKey]).hasHiddenExtension ?? false
            changes.hasHiddenExtension = !old
            try item.setResourceValues(changes)
            item.removeAllCachedResourceValues()
            guard try item.resourceValues(forKeys: [.hasHiddenExtensionKey]).hasHiddenExtension == !old else {
                throw Problem("文件系统无法切换扩展名显示。")
            }
        }
    }

    private static func uniqueOutput(_ directory: URL, stem: String, suffix: String = "",
                                     write: (URL) throws -> Void) throws -> URL {
        guard !stem.isEmpty, stem != ".", stem != "..", !stem.contains("/") else {
            throw Problem("无法得到有效的文件名。")
        }
        for count in 1...10000 {
            let name = stem + (count == 1 ? "" : " \(count)") + suffix
            let dest = directory.appendingPathComponent(name)
            do {
                try write(dest)
                return dest
            } catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
        }
        throw Problem("同名项目过多，请改名后重试。")
    }

    private static func makeDirectory(namedAfter url: URL) throws -> URL {
        let v = try url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let raw = v.isDirectory == true && v.isPackage != true ? url : url.deletingPathExtension()
        return try uniqueOutput(url.deletingLastPathComponent(), stem: raw.lastPathComponent) {
            try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false)
        }
    }

    private static let folderPresets: [(String, String)] = [
        ("App", "square.grid.2x2.fill"), ("Apple", "leaf.fill"), ("书本", "book.fill"),
        ("日历", "calendar"), ("云端", "cloud.fill"), ("Excel", "tablecells.fill"),
        ("文件", "doc.fill"), ("谷歌", "globe"), ("Mac OS 1", "desktopcomputer"),
        ("Mac OS 2", "macwindow"), ("Mac", "laptopcomputer"), ("邮件", "envelope.fill"),
        ("音乐", "music.note"), ("Pages", "doc.text.fill"), ("图片", "photo.fill"),
        ("PPT", "rectangle.on.rectangle.fill"), ("QQ", "bubble.left.fill"),
        ("视频", "video.fill"), ("微信", "bubble.left.and.bubble.right.fill"), ("Word", "text.alignleft")
    ]

    private static func folderArtwork(_ name: String, symbol: String) throws -> NSImage {
        let size = NSSize(width: 512, height: 512)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 512, pixelsHigh: 512,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep),
              let badge = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
                  .withSymbolConfiguration(.init(paletteColors: [.white])) else {
            throw Problem("无法生成“\(name)”文件夹图标。")
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        let frame = NSRect(origin: .zero, size: size)
        context.cgContext.clear(frame)
        let base = NSWorkspace.shared.icon(for: UTType.folder)
        base.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1)
        let ratio = min(174 / max(1, badge.size.width), 142 / max(1, badge.size.height))
        let w = badge.size.width * ratio, h = badge.size.height * ratio
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(calibratedRed: 0.01, green: 0.22, blue: 0.46, alpha: 0.45)
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        shadow.shadowBlurRadius = 5
        shadow.set()
        badge.draw(in: NSRect(x: 256 - w/2, y: 224 - h/2, width: w, height: h),
                   from: .zero, operation: .sourceOver, fraction: 0.98)
        context.flushGraphics()
        let output = NSImage(size: size)
        output.addRepresentation(rep)
        return output
    }

    private final class PresetGrid: NSView {
        private(set) var selectedIndex = 0

        init(_ icons: [NSImage]) {
            super.init(frame: NSRect(x: 0, y: 0, width: 450, height: 316))
            for (index, icon) in icons.enumerated() {
                let button = NSButton(title: LocalTools.folderPresets[index].0, target: self,
                                      action: #selector(selectPreset(_:)))
                button.frame = NSRect(x: (index % 5) * 90, y: (3 - index / 5) * 79, width: 88, height: 77)
                button.setButtonType(.pushOnPushOff)
                button.bezelStyle = .regularSquare
                button.font = .systemFont(ofSize: 12, weight: .medium)
                let thumbnail = icon.copy() as! NSImage
                thumbnail.size = NSSize(width: 48, height: 48)
                button.image = thumbnail
                button.imagePosition = .imageAbove
                button.imageScaling = .scaleProportionallyDown
                button.tag = index
                button.state = index == 0 ? .on : .off
                addSubview(button)
            }
        }

        required init?(coder: NSCoder) { nil }

        @objc private func selectPreset(_ sender: NSButton) {
            selectedIndex = sender.tag
            for case let button as NSButton in subviews {
                button.state = button === sender ? .on : .off
            }
        }
    }

    private static func pickFolderIcon() throws -> NSImage? {
        let icons = try folderPresets.map { try folderArtwork($0.0, symbol: $0.1) }
        let grid = PresetGrid(icons)
        let dialog = NSAlert()
        dialog.messageText = "选择文件夹图标"
        dialog.informativeText = "选中一个图标后点击应用，也可以从本机选择图片。"
        dialog.accessoryView = grid
        dialog.addButton(withTitle: "应用所选图标")
        dialog.addButton(withTitle: "取消")
        dialog.addButton(withTitle: "选择本地图片…")
        NSApp.activate(ignoringOtherApps: true)
        switch dialog.runModal() {
        case .alertFirstButtonReturn: return icons[grid.selectedIndex]
        case .alertThirdButtonReturn: break
        default: return nil
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "选择要用作文件夹图标的本地图片"
        panel.prompt = "使用图片"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
        let access = chosen.startAccessingSecurityScopedResource()
        defer { if access { chosen.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(chosen as CFURL, nil),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024
              ] as CFDictionary) else { throw Problem("无法读取所选图标图片。") }
        return NSImage(cgImage: bitmap, size: .zero)
    }

    private static func pickDesktop() throws -> URL? {
        guard let path = getpwuid(getuid())?.pointee.pw_dir else {
            throw Problem("无法确定当前用户的桌面位置。")
        }
        let desktop = URL(fileURLWithPath: String(cString: path), isDirectory: true)
            .appendingPathComponent("Desktop", isDirectory: true)
        let panel = NSOpenPanel()
        panel.directoryURL = desktop
        panel.prompt = "选择桌面"
        panel.message = "请选中当前用户的桌面，以便在桌面创建 Finder 替身。"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
        let actual = chosen.resolvingSymlinksInPath().standardizedFileURL.path
        let expected = desktop.resolvingSymlinksInPath().standardizedFileURL.path
        guard actual == expected else { throw Problem("请选择当前用户的桌面文件夹。") }
        return chosen
    }

    static func makeAlias(_ item: URL, in directory: URL) throws -> URL {
        let data = try item.bookmarkData(options: .suitableForBookmarkFile,
                                         includingResourceValuesForKeys: nil, relativeTo: nil)
        let temp = directory.appendingPathComponent(".rclick-alias-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = temp.appendingPathComponent("alias")
        try URL.writeBookmarkData(data, to: file)
        return try uniqueOutput(directory, stem: item.lastPathComponent + " 替身") {
            try FileManager.default.moveItem(at: file, to: $0)
        }
    }

    private static func previewWallpaper(_ sourceURL: URL) throws {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1240
              ] as CFDictionary), !NSScreen.screens.isEmpty else {
            throw Problem("请选择系统可读取的图片。")
        }
        let screens = NSScreen.screens
        let workspace = NSWorkspace.shared
        let dialog = NSAlert()
        dialog.messageText = "桌面壁纸预览"
        dialog.informativeText = "选择要更换壁纸的显示器。只有点击“设置壁纸”后才会生效，原文件不会被移动。"
        let body = NSView(frame: NSRect(x: 0, y: 0, width: 462, height: 302))
        let image = NSImageView(frame: NSRect(x: 0, y: 41, width: 462, height: 261))
        image.image = NSImage(cgImage: thumbnail, size: .zero)
        image.imageScaling = .scaleProportionallyUpOrDown
        body.addSubview(image)
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 2, width: 462, height: 29))
        for (i,screen) in screens.enumerated() {
            picker.addItem(withTitle: "\(i+1) · \(screen.localizedName)  \(Int(screen.frame.width)) × \(Int(screen.frame.height))")
        }
        if let index = screens.firstIndex(where: { $0.frame.contains(NSEvent.mouseLocation) }) { picker.selectItem(at: index) }
        body.addSubview(picker)
        dialog.accessoryView = body
        dialog.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        dialog.addButton(withTitle: "设置壁纸").keyEquivalent = ""
        NSApp.activate(ignoringOtherApps: true)
        guard dialog.runModal() == .alertSecondButtonReturn, screens.indices.contains(picker.indexOfSelectedItem) else { return }
        let screen = screens[picker.indexOfSelectedItem]
        guard NSScreen.screens.contains(screen) else { throw Problem("显示器已断开，请重新选择。") }
        let previous = workspace.desktopImageURL(for:screen)
        if previous == nil || !FileManager.default.isReadableFile(atPath: previous!.path) {
            let confirm = NSAlert()
            confirm.messageText = "无法确认能否恢复原壁纸"
            confirm.informativeText = "应用无法读取原壁纸。更换前请确认你有原图，或可在系统设置中恢复。"
            confirm.addButton(withTitle:"取消").keyEquivalent = "\r"
            confirm.addButton(withTitle:"继续更换").keyEquivalent = ""
            guard confirm.runModal() == .alertSecondButtonReturn else { return }
        }
        try workspace.setDesktopImageURL(sourceURL, for: screen, options: [:])
    }

    private static func askText() -> String? {
        let alert = NSAlert()
        alert.messageText = "生成二维码"
        alert.informativeText = "输入文字或网址，二维码将以 PNG 格式保存在当前文件夹。"
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 28))
        input.placeholderString = "文字或网址"
        alert.accessoryView = input
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = input
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? input.stringValue : nil
    }

    static func qrData(_ text: String) throws -> Data {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Problem("二维码内容不能为空。")
        }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let qr = filter.outputImage, qr.extent.width > 0 else {
            throw Problem("无法生成二维码，请减少文字后重试。")
        }
        let scale = max(4, floor(1024 / (qr.extent.width + 8)))
        let bounds = qr.extent.insetBy(dx: -4, dy: -4)
        let white = CIImage(color: .white).cropped(to: bounds)
        let png = qr.composited(over: white).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let data = CIContext(options: [.useSoftwareRenderer: true]).pngRepresentation(
                of: png, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()) else {
            throw Problem("无法编码二维码图片。")
        }
        return data
    }

    static func writeQR(_ text: String, in directory: URL) throws -> URL {
        let data = try qrData(text)
        return try uniqueOutput(directory, stem: "二维码", suffix: ".png") {
            try data.write(to: $0, options: .withoutOverwriting)
        }
    }

    /// Only local, ordinary files are read. Never interpret a folder or symlink as a stream.
    nonisolated static func summarize(_ urls: [URL]) throws -> String {
        var sections = [String]()
        for item in urls {
            try Task.checkCancellation()
            var lines = [item.lastPathComponent, "位置　\(item.path)"]
            do {
                let v = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                        .localizedTypeDescriptionKey, .contentModificationDateKey, .creationDateKey,
                        .isUserImmutableKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
                if let kind = v.localizedTypeDescription { lines.append("类型　\(kind)") }
                if let date = v.creationDate { lines.append("创建　\(date.formatted(date: .numeric, time: .standard))") }
                if let date = v.contentModificationDate { lines.append("修改　\(date.formatted(date: .numeric, time: .standard))") }
                if let locked = v.isUserImmutable { lines.append("锁定　\(locked ? "是" : "否")") }
                if v.isRegularFile == true && v.isSymbolicLink != true {
                    if let size = v.fileSize { lines.append("大小　\(size.formatted()) 字节") }
                    if v.isUbiquitousItem == true && v.ubiquitousItemDownloadingStatus == .notDownloaded {
                        lines.append("文件尚未下载，已略过校验。")
                    } else {
                        let handle = try FileHandle(forReadingFrom: item)
                        defer { try? handle.close() }
                        var sha = SHA256(), md = Insecure.MD5(), sha1 = Insecure.SHA1(), sha512 = SHA512()
                        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                            try Task.checkCancellation()
                            sha.update(data: data)
                            md.update(data: data)
                            sha1.update(data: data)
                            sha512.update(data: data)
                        }
                        lines.append("MD5　" + md.finalize().map { String(format: "%02x", $0) }.joined())
                        lines.append("SHA-1　" + sha1.finalize().map { String(format: "%02x", $0) }.joined())
                        lines.append("SHA-256　" + sha.finalize().map { String(format: "%02x", $0) }.joined())
                        lines.append("SHA-512　" + sha512.finalize().map { String(format: "%02x", $0) }.joined())
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { lines.append("未能读取完整信息，\(error.localizedDescription)") }
            sections.append(lines.joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }

    private static func showInfo(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "文件信息与校验值"
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 575, height: 295))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let view = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        view.isEditable = false
        view.isSelectable = true
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.string = text
        scroll.documentView = view
        alert.accessoryView = scroll
        alert.addButton(withTitle: "关闭")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // Quick Look renders the original document. Never print its on-screen view:
    // a spreadsheet may contain additional sheets, and a slide deck multiple pages.
    nonisolated enum OfficeRoute: Equatable, Sendable { case quickLook, wps }

    nonisolated static func officeRoute(_ url: URL) -> OfficeRoute? {
        guard url.isFileURL else { return nil }
        switch url.pathExtension.lowercased() {
        case "docx", "xlsx", "pptx", "doc", "xls", "ppt": return .quickLook
        case "wps", "et", "dps": return .wps
        default: return nil
        }
    }

    static func officeApplication(_ url: URL) -> URL? {
        let workspace = NSWorkspace.shared
        let wps = workspace.urlForApplication(withBundleIdentifier: "com.kingsoft.wpsoffice.mac")
        guard let app = wps ?? workspace.urlForApplication(toOpen: url),
              app.isFileURL, app.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL else { return nil }
        return app
    }

    static func officeOpenConfiguration() -> NSWorkspace.OpenConfiguration {
        let config = NSWorkspace.OpenConfiguration()
        config.isForPrinting = false
        config.addsToRecentItems = false
        config.activates = true
        config.allowsRunningApplicationSubstitution = false
        return config
    }

    private static func previewOffice(_ url: URL, route: OfficeRoute) async throws {
        let app = officeApplication(url)
        let name = app.map { $0.deletingPathExtension().lastPathComponent.lowercased() == "wpsoffice"
                           ? "WPS" : $0.deletingPathExtension().lastPathComponent } ?? "默认应用"
        let alert = NSAlert()
        alert.messageText = "打印预览 · \(url.lastPathComponent)"
        var preview: QLPreviewView?
        if route == .quickLook {
            let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 800)
            let frame = NSRect(x: 0, y: 0, width: max(360, min(730, visible.width - 220)),
                              height: max(210, min(490, visible.height - 310)))
            preview = QLPreviewView(frame: frame, style: .normal)
            preview?.shouldCloseWithWindow = false
            preview?.autostarts = false
            preview?.previewItem = url as NSURL
            alert.accessoryView = preview
        }
        let usage = app == nil
            ? "未找到可打开原文件的应用。可以选择已从原文件导出的 PDF 核对并打印。"
            : "用 \(name) 打开原文件后按 ⌘P，核对分页、纸张和打印范围。也可选择已导出的 PDF 查看系统打印预览。"
        let note = route == .wps ? "WPS 专用格式需在办公软件内查看实际排版。"
            : "下方为系统快速查看，可能无法完整显示分页或所有工作表。"
        alert.informativeText = note + "\n" + usage
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        let openButton = alert.addButton(withTitle: "用 \(name) 打开原件")
        openButton.isEnabled = app != nil
        openButton.keyEquivalent = ""
        alert.addButton(withTitle: "选择已导出的 PDF…").keyEquivalent = ""
        NSApp.activate(ignoringOtherApps: true)
        let choice = alert.runModal()
        preview?.close()
        if choice == .alertSecondButtonReturn, let app {
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: officeOpenConfiguration())
                return
            } catch {
                let retry = NSAlert()
                retry.messageText = "未能打开原文件"
                retry.informativeText = "请检查文件是否可读。若已另存为 PDF，可以选择该 PDF 进入系统打印预览。"
                retry.addButton(withTitle: "取消")
                retry.addButton(withTitle: "选择 PDF…")
                guard retry.runModal() == .alertSecondButtonReturn else { return }
            }
        } else if choice != .alertThirdButtonReturn {
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = url.deletingLastPathComponent()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "预览 PDF"
        panel.message = "请选择已从“\(url.lastPathComponent)”导出的 PDF。打印前请核对内容。"
        guard panel.runModal() == .OK, let pdf = panel.url else { return }
        let access = pdf.startAccessingSecurityScopedResource()
        defer { if access { pdf.stopAccessingSecurityScopedResource() } }
        guard pdf.pathExtension.lowercased() == "pdf", PDFDocument(url: pdf) != nil else {
            throw Problem("请选取可读取的 PDF。")
        }
        try printNative(pdf, type: .pdf)
    }

    private static func printFile(_ url: URL) async throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey, .fileSizeKey,
                                                       .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw Problem("请选择可打印的 Office、WPS、PDF、图片或文本文件。")
        }
        if let route = officeRoute(url) {
            guard (values.fileSize ?? 0) > 0 else { throw Problem("这是空文件，无法提供文档预览。") }
            try await previewOffice(url, route: route)
            return
        }
        guard let type = values.contentType else { throw Problem("无法识别文件格式。") }
        try printNative(url, type: type)
    }

    private static func printNative(_ url: URL, type: UTType) throws {
        let settings = NSPrintInfo.shared.copy() as! NSPrintInfo
        let operation: NSPrintOperation
        if type.conforms(to: .pdf) || type.conforms(to: .image) {
            let doc: PDFDocument
            if type.conforms(to: .pdf) {
                guard let file = PDFDocument(url: url), !file.isLocked, file.allowsPrinting else {
                    throw Problem("PDF 无法读取、尚未解锁或不允许打印。")
                }
                doc = file
            } else {
                guard let image = NSImage(contentsOf: url), let page = PDFPage(image: image) else {
                    throw Problem("无法加载待打印的图片。")
                }
                doc = PDFDocument()
                doc.insert(page, at: 0)
            }
            guard doc.pageCount > 0,
                  let op = doc.printOperation(for: settings, scalingMode: .pageScaleDownToFit, autoRotate: true) else {
                throw Problem("无法创建打印预览。")
            }
            operation = op
        } else if type.conforms(to: .plainText) || type.conforms(to: .rtf) {
            guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 10 * 1024 * 1024 else {
                throw Problem("文本超过 10 MB，请在编辑器内预览并打印。")
            }
            let width = max(120, settings.paperSize.width - settings.leftMargin - settings.rightMargin)
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
            view.isHorizontallyResizable = false
            view.isVerticallyResizable = true
            view.textContainer?.widthTracksTextView = true
            if type.conforms(to: .rtf) {
                let text = try NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                                  documentAttributes: nil)
                view.textStorage?.setAttributedString(text)
            } else {
                var encoding = String.Encoding.utf8
                view.string = try String(contentsOf: url, usedEncoding: &encoding)
                view.font = .systemFont(ofSize: 11)
            }
            if let container = view.textContainer, let layout = view.layoutManager {
                layout.ensureLayout(for: container)
                view.setFrameSize(NSSize(width: width, height: ceil(layout.usedRect(for: container).height) + 8))
            }
            settings.horizontalPagination = .fit
            settings.verticalPagination = .automatic
            settings.isVerticallyCentered = false
            operation = NSPrintOperation(view: view, printInfo: settings)
        } else {
            throw Problem("支持直接打印 PDF、常见图片、纯文本和 RTF。请将此文档转为 PDF 后再打印。")
        }
        operation.jobTitle = url.lastPathComponent
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        NSApp.activate(ignoringOtherApps: true)
        _ = operation.run()
    }
}
