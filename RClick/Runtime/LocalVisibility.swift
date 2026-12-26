// RClick Plus · Added or modified by Zdh129 on 2026-12-26 under GPL-3.0. See NOTICE.md.
import AppKit
import Darwin
import Foundation

/// Local file flags only. Never traverse a selected directory or follow a symlink.
nonisolated enum VisibilityPlan {
    struct Issue: LocalizedError {
        let text: String
        init(_ detail: String) { text = detail }
        var errorDescription: String? { text }
    }
    struct Entry: Sendable {
        let url: URL
        let device: dev_t
        let inode: ino_t
        let flags: UInt32
        let created: timespec
    }
    struct Batch: Sendable {
        let entries: [Entry]
        let hide: Bool
        let skipped: Int
    }

    static func plan(_ urls: [URL], bulk: Bool, hide: Bool) throws -> Batch {
        let fm = FileManager.default
        let home = LocalStorage.home.standardizedFileURL
        let blocked = Set(["/", "/Users", "/System", "/Library", "/Volumes", "/Applications", "/private", "/usr", "/opt", home.path, home.appendingPathComponent("Library").path])
        let special = Set(["Desktop","Documents","Downloads","Library","Pictures","Music","Movies","Public","Applications"])
        let candidates: [URL]
        if bulk {
            guard urls.count == 1, let parent = urls.first, parent.isFileURL,
                  !blocked.contains(parent.standardizedFileURL.path),
                  !blocked.contains(parent.resolvingSymlinksInPath().path),
                  !parent.path.hasPrefix("/System/") else {
                throw Issue("不能批量操作用户主目录、系统目录或磁盘根目录。")
            }
            let values = try parent.resourceValues(forKeys: [.isSymbolicLinkKey,.isDirectoryKey,.isPackageKey,.isVolumeKey])
            guard values.isDirectory == true, values.isSymbolicLink != true, values.isVolume != true,
                  values.isPackage != true else { throw Issue("请选择一个普通文件夹。") }
            candidates = try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil, options: [])
        } else {
            candidates = urls
        }
        var requests: [Entry] = []
        var skipped = 0
        var seen = Set<String>()
        for item in candidates {
            let url = item.standardizedFileURL
            guard seen.insert(url.path).inserted else { continue }
            var s = stat()
            guard url.isFileURL, !blocked.contains(url.path), !url.path.hasPrefix("/System/"),
                  !url.lastPathComponent.hasPrefix("."), url.lastPathComponent != "Icon\r",
                  !(url.deletingLastPathComponent().path == home.path && special.contains(url.lastPathComponent)),
                  lstat(url.path, &s) == 0,
                  (s.st_mode & S_IFMT == S_IFREG || s.st_mode & S_IFMT == S_IFDIR),
                  (try? url.resourceValues(forKeys: [.isVolumeKey]).isVolume) != true
            else { skipped += 1; continue }
            if (s.st_flags & UInt32(UF_HIDDEN) != 0) == hide { continue }
            requests.append(Entry(url: url, device: s.st_dev, inode: s.st_ino, flags: s.st_flags, created: s.st_birthtimespec))
        }
        return Batch(entries: requests, hide: hide, skipped: skipped)
    }

    static func apply(_ batch: Batch) throws {
        var failures: [String] = []
        for entry in batch.entries {
            let fd = Darwin.open(entry.url.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { failures.append(entry.url.lastPathComponent); continue }
            defer { close(fd) }
            var s = stat()
            guard fstat(fd,&s) == 0, s.st_dev == entry.device, s.st_ino == entry.inode,
                  s.st_birthtimespec.tv_sec == entry.created.tv_sec, s.st_birthtimespec.tv_nsec == entry.created.tv_nsec,
                  s.st_flags == entry.flags else { failures.append(entry.url.lastPathComponent); continue }
            let mask = UInt32(UF_HIDDEN)
            let flags = batch.hide ? s.st_flags | mask : s.st_flags & ~mask
            if fchflags(fd, flags) != 0 { failures.append(entry.url.lastPathComponent) }
        }
        if !failures.isEmpty {
            throw Issue("完成 \(batch.entries.count-failures.count) 项。以下项目已变更、被锁定或没有权限，未修改共 \(failures.count) 项。\n" + failures.prefix(6).joined(separator:"\n"))
        }
    }

    @MainActor static func run(_ urls: [URL], bulk: Bool, hide: Bool) async throws {
        let batch = try await Task.detached(priority: .userInitiated) { try plan(urls, bulk: bulk, hide: hide) }.value
        let name = hide ? "隐藏" : "取消隐藏"
        guard !batch.entries.isEmpty else { throw Issue("没有需要\(name)的普通项目。点号开头的文件、符号链接及受保护目录不参与此操作。") }
        if bulk || batch.skipped > 0 {
            let a = NSAlert()
            a.messageText = "\(name) \(batch.entries.count) 个项目？"
            let first = bulk ? "仅处理“\(urls[0].lastPathComponent)”内的第一层项目，不进入子目录。" : "只修改选中项目。"
            a.informativeText = first + "\n跳过 \(batch.skipped) 个特殊或受保护项目。文件内容和名称保持不变。\n\n" + batch.entries.prefix(5).map { $0.url.lastPathComponent }.joined(separator:"\n") + (batch.entries.count > 5 ? "\n…" : "")
            a.addButton(withTitle:"取消").keyEquivalent = "\r"
            a.addButton(withTitle:"确认" + name).keyEquivalent = ""
            NSApp.activate(ignoringOtherApps:true)
            guard a.runModal() == .alertSecondButtonReturn else { return }
        }
        try await Task.detached(priority: .userInitiated) { try apply(batch) }.value
    }
}
