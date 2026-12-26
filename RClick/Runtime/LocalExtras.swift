// RClick Plus · Added or modified by Zdh129 on 2026-12-26 under GPL-3.0. See NOTICE.md.
import AppKit
import CoreFoundation
import Darwin
import Foundation

@MainActor
enum LocalExtras {
    nonisolated struct Failure: LocalizedError {
        let detail: String
        init(_ detail: String) { self.detail = detail }
        var errorDescription: String? { detail }
    }

    static func run(id: String, urls: [URL]) async throws -> [URL] {
        switch id {
        case "scan":
            guard urls.count == 1, let url = urls.first, url.isFileURL else {
                throw Failure("请只选择一个本地目录或磁盘。")
            }
            let task = Task.detached(priority: .utility) { try scan(url) }
            let result = try await withTaskCancellationHandler(operation: {
                try await task.value
            }, onCancel: { task.cancel() })
            try Task.checkCancellation()
            display(result, root: url)
        case "fix-name":
            guard !urls.isEmpty else { throw Failure("请选择一个文件或文件夹。") }
            var changes = [URL]()
            for url in urls {
                let original = try identify(url)
                let options = candidates(url.lastPathComponent)
                if options.isEmpty {
                    if urls.count == 1 { throw Failure("没有找到可逆的编码转换候选，已保留原文件名。") }
                    continue
                }
                let dialog = NSAlert()
                dialog.messageText = "预览文件名修复"
                dialog.informativeText = "原名　\(visibleName(url.lastPathComponent))\n位置　\(url.deletingLastPathComponent().path)\n\n转换结果可能不准确，请自行选择并核对。"
                let list = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 520, height: 30))
                list.addItem(withTitle: "请选择一个候选名称…")
                for option in options { list.addItem(withTitle: "\(option.name)　[\(option.encoding)]") }
                list.selectItem(at: 0)
                dialog.accessoryView = list
                dialog.addButton(withTitle: "核对名称")
                dialog.addButton(withTitle: "取消")
                if urls.count > 1 { dialog.addButton(withTitle: "跳过此项") }
                NSApp.activate(ignoringOtherApps: true)
                let response = dialog.runModal()
                if response == .alertThirdButtonReturn { continue }
                guard response == .alertFirstButtonReturn else { return changes }
                guard options.indices.contains(list.indexOfSelectedItem - 1) else {
                    throw Failure("未选择候选名称，原文件名已保留。")
                }
                let name = options[list.indexOfSelectedItem - 1].name
                let confirm = NSAlert()
                confirm.messageText = "确认修改这一项的名称？"
                confirm.informativeText = "原名　\(visibleName(url.lastPathComponent))\n新名　\(name)\n\n只修改名称，不改变内容。已有同名项目时不会覆盖。"
                confirm.addButton(withTitle: "保留原名").keyEquivalent = "\u{1b}"
                confirm.addButton(withTitle: "确认改名").keyEquivalent = ""
                guard confirm.runModal() == .alertSecondButtonReturn else { continue }
                changes.append(try rename(url, to: name, identity: original))
            }
            return changes
        case "baidu", "google":
            try translate(id)
        default: throw Failure("没有这个操作。")
        }
        return []
    }

    // MARK: - Read-only scan. Each descent is relative to an open directory FD.
    nonisolated struct Entry: Sendable {
        let path: String
        let bytes: Int64
    }
    nonisolated struct Report: Sendable {
        var files = 0, directories = 0, links = 0, skipped = 0, hardLinks = 0
        var logical: Int64 = 0, allocated: Int64 = 0
        var topFiles: [Entry] = [], topDirs: [Entry] = []
    }
    nonisolated private static func keep(_ item: Entry, in list: inout [Entry]) {
        if list.count == 12, let last = list.last, last.bytes >= item.bytes { return }
        list.append(item)
        list.sort { $0.bytes == $1.bytes ? $0.path < $1.path : $0.bytes > $1.bytes }
        if list.count > 12 { list.removeLast() }
    }

    nonisolated static func scan(_ root: URL) throws -> Report {
        guard root.isFileURL else { throw Failure("仅支持本地目录。") }
        let fd = open(root.path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("无法打开所选目录。请检查读取权限，且不要选择符号链接。") }
        var rootStat = stat()
        guard fstat(fd, &rootStat) == 0 else { close(fd); throw Failure("无法读取此目录的属性。") }
        var report = Report(), seen = Set<ino_t>()
        func visit(_ descriptor: Int32, prefix: String, depth: Int) throws {
            guard let stream = fdopendir(descriptor) else {
                close(descriptor)
                if depth == 0 { throw Failure("无法读取目录内容。") }
                report.skipped += 1
                return
            }
            defer { closedir(stream) }
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let ptr = readdir(stream) else {
                    if errno != 0 { report.skipped += 1 }
                    break
                }
                let length = Int(ptr.pointee.d_namlen)
                let name = withUnsafeBytes(of: &ptr.pointee.d_name) { String(bytes: $0.prefix(length), encoding: .utf8) }
                guard let name, !name.contains("/") else { report.skipped += 1; continue }
                if name == "." || name == ".." { continue }
                var st = stat()
                guard fstatat(descriptor, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_dev == rootStat.st_dev else {
                    report.skipped += 1
                    continue
                }
                let path = prefix.isEmpty ? name : prefix + "/" + name
                switch st.st_mode & mode_t(S_IFMT) {
                case mode_t(S_IFLNK):
                    report.links += 1
                case mode_t(S_IFDIR):
                    guard depth < 128 else { report.skipped += 1; continue }
                    let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else { report.skipped += 1; continue }
                    var checked = stat()
                    guard fstat(child, &checked) == 0, checked.st_ino == st.st_ino, checked.st_dev == st.st_dev else {
                        close(child)
                        report.skipped += 1
                        continue
                    }
                    report.directories += 1
                    let before = report.allocated
                    try visit(child, prefix: path, depth: depth + 1)
                    if depth == 0 { keep(Entry(path: path, bytes: report.allocated - before), in: &report.topDirs) }
                case mode_t(S_IFREG):
                    if st.st_nlink > 1 && !seen.insert(st.st_ino).inserted { report.hardLinks += 1; continue }
                    let bytes = Int64(st.st_blocks) * 512
                    report.files += 1
                    report.logical += Int64(st.st_size)
                    report.allocated += bytes
                    keep(Entry(path: path, bytes: bytes), in: &report.topFiles)
                default: report.skipped += 1
                }
            }
        }
        try visit(fd, prefix: "", depth: 0)
        return report
    }

    private static func display(_ report: Report, root: URL) {
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        func rows(_ entries: [Entry]) -> String {
            entries.isEmpty ? "无" : entries.map { "\(size($0.bytes))　\($0.path)" }.joined(separator: "\n")
        }
        let content = """
        \(root.path)
        文件 \(report.files)　文件夹 \(report.directories)　符号链接 \(report.links)　重复硬链接 \(report.hardLinks)　其他跳过 \(report.skipped)
        文件大小合计 \(size(report.logical))　已分配空间约 \(size(report.allocated))

        一级子目录占用（最多 12 项）
        \(rows(report.topDirs))

        文件占用（含子目录，最多 12 项）
        \(rows(report.topFiles))

        仅读取当前卷可访问的文件属性，不跟随符号链接或进入其他卷。硬链接去重。共享数据块、快照等可能使统计值与磁盘实际占用不同。
        """
        let alert = NSAlert()
        alert.messageText = "目录占用统计"
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 575, height: 355))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        text.isEditable = false
        text.isSelectable = true
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.font = .systemFont(ofSize: 13)
        text.string = content
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: "关闭")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: - Reversible name candidates. No replacement characters or overwrites.
    struct Candidate { let name: String; let encoding: String }
    struct Identity {
        let device: dev_t
        let inode: ino_t
    }

    private static func visibleName(_ name: String) -> String {
        name.unicodeScalars.map { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator:
                return String(format: "<U+%04X>", scalar.value)
            default: return String(scalar)
            }
        }.joined()
    }

    private static func safeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 &&
        name.rangeOfCharacter(from: .controlCharacters) == nil &&
        name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\u{fffd}\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}")) == nil
    }

    static func candidates(_ name: String) -> [Candidate] {
        let source = name.precomposedStringWithCanonicalMapping
        guard !source.utf8.allSatisfy({ $0 < 128 }) else { return [] }
        func encoding(_ id: UInt32) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(id))
        }
        let gb = encoding(0x0632), big5 = encoding(0x0A03), dos = encoding(0x0400)
        let from: [(String, String.Encoding)] = [
            ("西欧", .isoLatin1), ("Windows-1252", .windowsCP1252), ("Mac Roman", .macOSRoman),
            ("GB18030", gb), ("Big5", big5), ("Shift-JIS", .shiftJIS), ("DOS 437", dos)
        ]
        let to: [(String, String.Encoding)] = [("UTF-8", .utf8), ("GB18030", gb), ("Big5", big5), ("Shift-JIS", .shiftJIS)]
        var results = [Candidate](), used = Set([source])
        for (toName, toEncoding) in to {
            for (fromName, fromEncoding) in from where fromEncoding != toEncoding {
                guard let data = source.data(using: fromEncoding, allowLossyConversion: false),
                      String(data: data, encoding: fromEncoding) == source,
                      let converted = String(data: data, encoding: toEncoding), safeName(converted),
                      converted.data(using: toEncoding, allowLossyConversion: false) == data,
                      converted.hasPrefix(".") == source.hasPrefix("."),
                      used.insert(converted).inserted else { continue }
                results.append(Candidate(name: converted, encoding: "\(fromName) → \(toName)"))
            }
        }
        return results
    }

    static func identify(_ url: URL) throws -> Identity {
        var st = stat()
        guard url.isFileURL, !url.lastPathComponent.isEmpty, ![".", "..", "/"].contains(url.lastPathComponent),
              lstat(url.path, &st) == 0,
              [mode_t(S_IFREG), mode_t(S_IFDIR)].contains(st.st_mode & mode_t(S_IFMT)) else {
            throw Failure("请选择普通文件或文件夹，不能重命名链接或特殊项目。")
        }
        return Identity(device: st.st_dev, inode: st.st_ino)
    }

    static func rename(_ item: URL, to name: String, identity: Identity) throws -> URL {
        guard safeName(name), name != item.lastPathComponent else { throw Failure("目标名称不合法或未改变。") }
        let parent = item.deletingLastPathComponent()
        let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("无法访问原文件夹，请检查权限。") }
        defer { close(fd) }
        var current = stat()
        guard fstatat(fd, item.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_dev == identity.device, current.st_ino == identity.inode else {
            throw Failure("预览后源项目已改变，未执行改名。")
        }
        guard renameatx_np(fd, item.lastPathComponent, fd, name, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw Failure("目标“\(name)”已经存在，未覆盖任何文件。") }
            throw Failure("文件名未改变，请检查写权限、锁定状态及磁盘是否支持防覆盖改名。")
        }
        return parent.appendingPathComponent(name)
    }

    // MARK: - Web translations: no file data or clipboard is read.
    static func translationURL(_ service: String, text: String, english: Bool) throws -> URL {
        guard ["baidu", "google"].contains(service),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure("请输入需要翻译的文字。") }
        let google = service == "google"
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = google ? "translate.google.com" : "fanyi.baidu.com"
        parts.path = google ? "/" : "/mtpe-individual/multimodal"
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let encoded = text.addingPercentEncoding(withAllowedCharacters: allowed), encoded.utf8.count <= 7500 else {
            throw Failure("文字太长，请分段翻译。")
        }
        parts.percentEncodedQuery = google
            ? "sl=auto&tl=\(english ? "en" : "zh-CN")&text=\(encoded)&op=translate"
            : "query=\(encoded)&lang=auto2\(english ? "en" : "zh")"
        guard let url = parts.url else { throw Failure("未能生成翻译链接。") }
        return url
    }

    static func translate(_ service: String, selectedText: String = "") throws {
        let title = service == "google" ? "Google 翻译" : "百度翻译"
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "点击发送后，浏览器将打开\(title)官网，输入的文字会通过网址发送给该服务，可能保存在浏览历史中。请勿输入敏感信息。不会上传所选文件或读取剪贴板。"
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 450, height: 148))
        let field = NSScrollView(frame: NSRect(x: 0, y: 36, width: 450, height: 112))
        field.hasVerticalScroller = true
        field.borderType = .bezelBorder
        let text = NSTextView(frame: NSRect(origin: .zero, size: field.contentSize))
        text.isRichText = false
        text.string = selectedText
        text.setSelectedRange(NSRange(location: 0, length: 0))
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.font = .systemFont(ofSize: 14)
        text.textContainerInset = NSSize(width: 5, height: 5)
        field.documentView = text
        let language = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 180, height: 28))
        language.addItems(withTitles: ["翻译成简体中文", "翻译成英文"])
        container.addSubview(field)
        container.addSubview(language)
        alert.accessoryView = container
        alert.window.initialFirstResponder = text
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "发送给\(title)并打开").keyEquivalent = ""
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        let url = try translationURL(service, text: text.string, english: language.indexOfSelectedItem == 1)
        guard NSWorkspace.shared.open(url) else { throw Failure("无法打开浏览器。") }
    }
}
