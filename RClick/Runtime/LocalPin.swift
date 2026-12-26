// RClick Plus · Added or modified by Zdh129 on 2026-12-26 under GPL-3.0. See NOTICE.md.
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ScreenCaptureKit

/// One independent floating panel per selected image. The original is opened read-only.
@MainActor
enum LocalPin {
    private static var panels: [UUID: PinController] = [:]

    private static var choosing = false

    private static func present(_ image: CGImage, named title: String) {
        let token = UUID()
        let controller = PinController(image: image, title: title)
        controller.onClose = { panels[token] = nil }
        panels[token] = controller
        controller.present(offset: (panels.count - 1) % 8)
    }

    private static func capture() async throws {
        guard !choosing else { throw PinFailure("请先完成或取消正在进行的截图。") }
        choosing = true
        defer { choosing = false }
        let alert = NSAlert()
        alert.messageText = "截图并贴到屏幕上"
        alert.informativeText = "只截取你选定的一个窗口或拖出的区域。图片只在本机显示，选择“另存副本”后才会写入文件。"
        alert.addButton(withTitle: "选择窗口")
        alert.addButton(withTitle: "框选区域")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        NSApp.activate()
        let choice = alert.runModal()
        guard !Task.isCancelled else { return }
        let photo: CGImage?
        switch choice {
        case .alertFirstButtonReturn:
            let picker = PinWindowPicker()
            photo = try await picker.choose()
        case .alertSecondButtonReturn:
            guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                throw PinFailure("系统未允许框选截图。请在“系统设置 → 隐私与安全性 → 屏幕与系统录音”中确认授权，或改用“选择窗口”。")
            }
            guard let display = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main,
                  let primary = NSScreen.screens.first else { throw PinFailure("找不到用于框选的显示器。") }
            let panel = PinSelectionPanel(display: display, primaryTop: primary.frame.maxY)
            guard let rect = await panel.select() else { return }
            // Let WindowServer remove our overlay. Never read the desktop while dragging.
            try await Task.sleep(for: .milliseconds(180))
            do { photo = try await SCScreenshotManager.captureImage(in: rect) }
            catch { throw PinFailure("未截取区域。请检查系统的屏幕录制权限，或改用“选择窗口”。") }
        default: return
        }
        guard let photo, !Task.isCancelled else { return }
        present(photo, named: "截图 " + Date.now.formatted(.dateTime.hour().minute().second()).replacingOccurrences(of: ":", with: "-"))
    }

    private static func openInIShot(_ urls: [URL]) async throws {
        let valid = await Task.detached(priority: .userInitiated) {
            !urls.isEmpty && urls.allSatisfy(PinCaptureGeometry.isIShotFile)
        }.value
        guard valid else {
            throw PinFailure("请选择 PNG、JPEG 或 TIFF 图片，再用 iShot 打开。")
        }
        let workspace = NSWorkspace.shared
        guard let app = workspace.urlForApplication(withBundleIdentifier: "cn.better365.ishot") else {
            throw PinFailure("未找到 iShot。你也可以使用内置的贴图和标注。")
        }
        do { _ = try await workspace.open(urls, withApplicationAt: app, configuration: .init()) }
        catch { throw PinFailure("iShot 未能打开图片，请检查图片格式及读取权限。") }
    }

    static func run(id: String, urls: [URL]) async throws -> [URL] {
        if id == "capture-pin" { try await capture(); return [] }
        if id == "ishot-open" { try await openInIShot(urls); return [] }
        guard id == "pin", !urls.isEmpty else { throw PinFailure("请先选中需要贴到屏幕上的图片。") }
        guard urls.count <= 12 else { throw PinFailure("一次最多贴 12 张图片。") }
        let images = try await Task.detached(priority: .userInitiated) {
            var count = 0
            return try urls.map { url in
                let image = try PinArtwork.load(url)
                count += image.width * image.height
                guard count <= 80_000_000 else { throw PinFailure("所选图片过大，请分批贴图。") }
                return image
            }
        }.value
        for (url, image) in zip(urls, images) {
            present(image, named: url.lastPathComponent)
        }
        // Saving is a separate, user-initiated action in the panel.
        return []
    }
}

private nonisolated struct PinFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

nonisolated struct PinStroke: Sendable, Equatable {
    let color: Int
    let width: CGFloat
    var points: [CGPoint]
}

/// Strokes always use oriented image pixels. Resizing the window never changes the export.
nonisolated enum PinArtwork {
    static func load(_ url: URL) throws -> CGImage {
        guard url.isFileURL, let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { throw PinFailure("无法打开图片「\(url.lastPathComponent)」。") }
        guard w <= 50_000_000 / h else { throw PinFailure("图片超过五千万像素，请先缩小。") }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(w, h)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            throw PinFailure("读取图片失败，请确认图片格式及文件夹权限。")
        }
        return image
    }

    static func paint(_ image: CGImage, strokes: [PinStroke], in rect: CGRect, context c: CGContext) {
        guard rect.width > 0, rect.height > 0 else { return }
        c.saveGState()
        defer { c.restoreGState() }
        c.clip(to: rect)
        c.interpolationQuality = .high
        c.draw(image, in: rect)
        c.translateBy(x: rect.minX, y: rect.minY)
        c.scaleBy(x: rect.width / CGFloat(image.width), y: rect.height / CGFloat(image.height))
        c.setLineCap(.round)
        c.setLineJoin(.round)
        for mark in strokes {
            guard let first = mark.points.first else { continue }
            let color: CGColor
            switch mark.color {
            case 1: color = CGColor(srgbRed: 0.03, green: 0.47, blue: 1, alpha: 1)
            case 2: color = CGColor(srgbRed: 0.05, green: 0.76, blue: 0.37, alpha: 1)
            case 3: color = CGColor(srgbRed: 1, green: 0.80, blue: 0.04, alpha: 1)
            case 4: color = CGColor(gray: 1, alpha: 1)
            case 5: color = CGColor(gray: 0, alpha: 1)
            default: color = CGColor(srgbRed: 1, green: 0.16, blue: 0.18, alpha: 1)
            }
            if mark.points.count == 1 {
                c.setFillColor(color)
                c.fillEllipse(in: CGRect(x: first.x - mark.width / 2, y: first.y - mark.width / 2,
                                         width: mark.width, height: mark.width))
            } else {
                c.setStrokeColor(color)
                c.setLineWidth(mark.width)
                c.beginPath()
                c.addLines(between: mark.points)
                c.strokePath()
            }
        }
    }

    static func save(_ image: CGImage, strokes: [PinStroke], to url: URL) throws {
        let bytes = NSMutableData()
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let dest = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { throw PinFailure("无法生成标注副本，请释放内存后再试。") }
        paint(image, strokes: strokes, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), context: context)
        guard let result = context.makeImage() else { throw PinFailure("绘制标注失败。") }
        CGImageDestinationAddImage(dest, result, nil)
        guard CGImageDestinationFinalize(dest) else { throw PinFailure("无法编码 PNG 图片。") }
        // Never replace an existing file, including a hard link or symlink to the source.
        do { try (bytes as Data).write(to: url, options: .withoutOverwriting) }
        catch { throw PinFailure("保存失败。请使用未占用的文件名，并确认有写入权限和足够的磁盘空间。") }
    }
}

@MainActor
private final class PinCanvas: NSView {
    let image: CGImage
    var drawing = false
    var color = 0
    private(set) var strokes: [PinStroke] = []
    var onChange: (() -> Void)?
    private var trackingStroke = false
    private var imageFrame: CGRect {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let scale = min(bounds.width / w, bounds.height / h)
        return CGRect(x: (bounds.width - w * scale) / 2, y: (bounds.height - h * scale) / 2,
                      width: w * scale, height: h * scale)
    }

    init(image: CGImage) {
        self.image = image
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.setFillColor(NSColor.underPageBackgroundColor.cgColor)
        c.fill(bounds)
        PinArtwork.paint(image, strokes: strokes, in: imageFrame, context: c)
    }

    private func pixel(_ p: CGPoint) -> CGPoint {
        let r = imageFrame
        return CGPoint(x: (p.x - r.minX) * CGFloat(image.width) / r.width,
                       y: (p.y - r.minY) * CGFloat(image.height) / r.height)
    }

    override func mouseDown(with event: NSEvent) {
        trackingStroke = false
        let point = convert(event.locationInWindow, from: nil)
        guard drawing, imageFrame.contains(point) else { window?.performDrag(with: event); return }
        let width = max(1, 3.5 * CGFloat(image.width) / imageFrame.width)
        strokes.append(PinStroke(color: color, width: width, points: [pixel(point)]))
        trackingStroke = true
        needsDisplay = true
        onChange?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard trackingStroke, !strokes.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        strokes[strokes.count - 1].points.append(pixel(point))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) { trackingStroke = false }

    func undoStroke() {
        guard !strokes.isEmpty else { return }
        trackingStroke = false
        strokes.removeLast()
        needsDisplay = true
        onChange?()
    }
}

@MainActor
private final class PinController: NSObject, NSWindowDelegate, NSOpenSavePanelDelegate {
    private let panel: NSPanel
    private let canvas: PinCanvas
    private let sourceTitle: String
    private let mode = NSSegmentedControl(labels: ["拖动", "画笔"], trackingMode: .selectOne, target: nil, action: nil)
    private let colors = NSPopUpButton(frame: .zero, pullsDown: false)
    private let undoButton = NSButton(title: "撤销", target: nil, action: nil)
    private let saveButton = NSButton(title: "另存副本…", target: nil, action: nil)
    private var savedStrokes: [PinStroke] = []
    var onClose: (() -> Void)?

    init(image: CGImage, title: String) {
        self.sourceTitle = title
        canvas = PinCanvas(image: image)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 370),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow],
                        backing: .buffered, defer: false)
        super.init()
        panel.delegate = self
        panel.title = title
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.contentMinSize = NSSize(width: 362, height: 146)
        mode.selectedSegment = 0
        mode.target = self
        mode.action = #selector(changeMode)
        colors.addItems(withTitles: ["红色", "蓝色", "绿色", "黄色", "白色", "黑色"])
        colors.target = self
        colors.action = #selector(changeColor)
        colors.toolTip = "选择颜色并切换到画笔"
        undoButton.target = self
        undoButton.action = #selector(undoStroke)
        undoButton.isEnabled = false
        saveButton.target = self
        saveButton.action = #selector(saveCopy)
        canvas.onChange = { [weak self] in
            guard let self else { return }
            self.undoButton.isEnabled = !self.canvas.strokes.isEmpty
            self.panel.isDocumentEdited = self.canvas.strokes != self.savedStrokes
        }
        let row = NSStackView(views: [mode, colors, undoButton, saveButton])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        let content = NSView()
        panel.contentView = content
        for v in [row, canvas] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            row.centerYAnchor.constraint(equalTo: content.topAnchor, constant: 21),
            canvas.topAnchor.constraint(equalTo: content.topAnchor, constant: 42),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        panel.contentMinSize.width = max(362, row.fittingSize.width + 24)
    }

    func present(offset: Int) {
        let screen = NSScreen.screens.first { $0.visibleFrame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
        let w = CGFloat(canvas.image.width), h = CGFloat(canvas.image.height)
        let factor = min(1, visible.width * 0.55 / w, visible.height * 0.60 / h)
        panel.setContentSize(NSSize(width: max(panel.contentMinSize.width, w * factor), height: max(146, h * factor + 42)))
        let d = CGFloat(offset) * 22
        panel.setFrameTopLeftPoint(CGPoint(x: min(visible.maxX - panel.frame.width, visible.midX - panel.frame.width / 2 + d),
                                          y: max(visible.minY + panel.frame.height, visible.midY + panel.frame.height / 2 - d)))
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    @objc private func changeMode() { canvas.drawing = mode.selectedSegment == 1 }
    @objc private func changeColor() {
        canvas.color = colors.indexOfSelectedItem
        mode.selectedSegment = 1
        changeMode()
    }
    @objc private func undoStroke() { canvas.undoStroke() }

    @objc private func saveCopy() {
        NSApp.activate()
        let save = NSSavePanel()
        save.delegate = self
        save.allowedContentTypes = [.png]
        save.nameFieldStringValue = (sourceTitle as NSString).deletingPathExtension + "-标注.png"
        save.title = "另存为 PNG 副本"
        save.message = "请使用新的文件名，已有文件不会被覆盖。"
        save.beginSheetModal(for: panel) { [weak self] status in
            guard let self, status == .OK, let url = save.url else { return }
            let image = self.canvas.image, strokes = self.canvas.strokes
            self.saveButton.isEnabled = false
            Task { @MainActor in
                defer { self.saveButton.isEnabled = true }
                do {
                    try await Task.detached(priority: .userInitiated) { try PinArtwork.save(image, strokes: strokes, to: url) }.value
                    self.panel.title = "已保存 · " + url.lastPathComponent
                    self.savedStrokes = strokes
                    self.panel.isDocumentEdited = self.canvas.strokes != strokes
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "未能保存副本"
                    alert.informativeText = error.localizedDescription
                    _ = await alert.beginSheetModal(for: self.panel)
                }
            }
        }
    }

    func panel(_ sender: Any, validate url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            throw PinFailure("已有同名文件，请另选一个名称，原图和已有副本均会保留。")
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard panel.attachedSheet == nil, saveButton.isEnabled else { return false }
        guard panel.isDocumentEdited else { return true }
        let alert = NSAlert()
        alert.messageText = "放弃尚未保存的标注？"
        alert.informativeText = "原图不会改变。你也可以返回后选择“另存副本”。"
        alert.addButton(withTitle: "继续标注")
        alert.addButton(withTitle: "放弃并关闭")
        alert.beginSheetModal(for: panel) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.panel.close() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}

nonisolated enum PinCaptureGeometry {
    static func isIShotFile(_ url: URL) -> Bool {
        guard url.isFileURL, ["png", "jpg", "jpeg", "tif", "tiff"].contains(url.pathExtension.lowercased()),
              let flags = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              flags.isRegularFile == true, flags.isSymbolicLink != true,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let format = CGImageSourceGetType(src) as String?,
              [UTType.png.identifier, UTType.jpeg.identifier, UTType.tiff.identifier].contains(format)
              else { return false }
        return true
    }

    // AppKit uses the bottom left, ScreenCaptureKit the top left of the primary display.
    static func selection(_ start: CGPoint, _ end: CGPoint, clippedTo screen: CGRect, primaryTop: CGFloat) -> CGRect? {
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(start.x - end.x), height: abs(start.y - end.y)).intersection(screen)
        guard !rect.isNull, rect.width >= 3, rect.height >= 3 else { return nil }
        return CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// A one-shot system window selection. No display or application picker is enabled.
@MainActor
private final class PinWindowPicker: NSObject, SCContentSharingPickerObserver {
    private var answer: CheckedContinuation<CGImage?, Error>?
    private var started = false
    private var previousConfiguration: SCContentSharingPickerConfiguration?
    private var previousActive = false

    func choose() async throws -> CGImage? {
        let picker = SCContentSharingPicker.shared
        previousConfiguration = picker.defaultConfiguration
        previousActive = picker.isActive
        defer {
            picker.remove(self)
            picker.isActive = previousActive
            if let previousConfiguration { picker.defaultConfiguration = previousConfiguration }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                answer = continuation
                var config = SCContentSharingPickerConfiguration()
                config.allowedPickerModes = [.singleWindow]
                config.allowsChangingSelectedContent = false
                picker.defaultConfiguration = config
                picker.add(self)
                picker.isActive = true
                picker.present(using: .window)
            }
        } onCancel: { Task { @MainActor in self.finish(.success(nil)) } }
    }

    private func finish(_ result: Result<CGImage?, Error>) {
        let reply = answer
        answer = nil
        reply?.resume(with: result)
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor in finish(.success(nil)) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in finish(.failure(PinFailure("系统无法打开窗口选择器，请稍后重试。"))) }
    }

    // ScreenCaptureKit delivers this immutable selection on an arbitrary queue.
    private nonisolated struct Choice: @unchecked Sendable { let filter: SCContentFilter }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        guard stream == nil else { return }
        let selected = Choice(filter: filter)
        Task { @MainActor in
            guard answer != nil, !started else { return }
            started = true
            let chosen = selected.filter
            let w = chosen.contentRect.width * CGFloat(chosen.pointPixelScale)
            let h = chosen.contentRect.height * CGFloat(chosen.pointPixelScale)
            guard chosen.style == .window, w.isFinite, h.isFinite, w >= 1, h >= 1, w * h <= 50_000_000 else {
                finish(.failure(PinFailure("请选择一个可截取的单独窗口。")))
                return
            }
            let settings = SCStreamConfiguration()
            settings.width = Int(w.rounded())
            settings.height = Int(h.rounded())
            settings.showsCursor = false
            settings.ignoreShadowsSingleWindow = true
            settings.includeChildWindows = false
            do {
                let image = try await SCScreenshotManager.captureImage(contentFilter: chosen, configuration: settings)
                finish(.success(image))
            } catch { finish(.failure(PinFailure("未截取窗口，请确认窗口仍可见并允许系统截图。"))) }
        }
    }
}

@MainActor
private final class PinSelectionPanel: NSPanel {
    private var callback: CheckedContinuation<CGRect?, Never>?
    private let surface = PinSelectionView()
    private let primaryTop: CGFloat
    override var canBecomeKey: Bool { true }

    init(display: NSScreen, primaryTop: CGFloat) {
        self.primaryTop = primaryTop
        super.init(contentRect: display.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(display.frame, display: false)
        isReleasedWhenClosed = false
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = surface
        surface.onSelection = { [weak self] start, end in
            guard let self else { return }
            let rect = PinCaptureGeometry.selection(self.convertPoint(toScreen: start), self.convertPoint(toScreen: end),
                                                    clippedTo: self.frame, primaryTop: self.primaryTop)
            self.finish(rect)
        }
    }
    func select() async -> CGRect? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                callback = continuation
                makeKeyAndOrderFront(nil)
            }
        } onCancel: { Task { @MainActor in self.finish(nil) } }
    }
    private func finish(_ selection: CGRect?) {
        guard let reply = callback else { return }
        callback = nil
        orderOut(nil)
        reply.resume(returning: selection)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { finish(nil) } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { finish(nil) }
    override func rightMouseDown(with event: NSEvent) { finish(nil) }
    override func resignKey() { super.resignKey(); finish(nil) }
}

@MainActor
private final class PinSelectionView: NSView {
    var onSelection: ((CGPoint, CGPoint) -> Void)?
    private var start: CGPoint?
    private var end: CGPoint?
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        end = start
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        end = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let start else { return }
        onSelection?(start, convert(event.locationInWindow, from: nil))
    }
    override func rightMouseDown(with event: NSEvent) { window?.cancelOperation(nil) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.32).setFill()
        bounds.fill(using: .copy)
        if let start, let end {
            let selection = CGRect(x: min(start.x,end.x), y: min(start.y,end.y),
                                   width: abs(start.x-end.x), height: abs(start.y-end.y))
            NSColor.clear.setFill()
            selection.fill(using: .copy)
            NSColor.white.setStroke()
            NSBezierPath(rect: selection).stroke()
        } else {
            let label = NSAttributedString(string: "拖动框选截图区域 · 按 Esc 或右键取消",
                                           attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 16, weight: .medium)])
            let rect = CGRect(x: bounds.midX - label.size().width / 2, y: bounds.midY, width: label.size().width, height: label.size().height)
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: -18, dy: -12), xRadius: 12, yRadius: 12).fill()
            label.draw(at: rect.origin)
        }
    }
}
