// RClick Plus · Added or modified by Zdh129 on 2026-12-26 under GPL-3.0. See NOTICE.md.
// Local additions to RClick. No promises are written to the system pasteboard.
import AppKit
import Darwin
import Foundation

@MainActor
enum LocalTransfer {
    private static var pending: [TransferEntry] = []
    private static var lastMove: [TransferChange] = []
    private static var busy = false

    static var hasCut: Bool { !pending.isEmpty }
    static var cutCount: Int { pending.count }
    static var canUndo: Bool { !lastMove.isEmpty }

    static func run(id: String, urls: [URL]) async throws -> [URL] {
        guard !busy else { throw TransferIssue("上一个文件操作正在进行，请稍后再试。") }
        busy = true
        defer { busy = false }
        if id == "cancel-cut" { pending.removeAll(); return [] }
        if id == "dissolve" {
            let plan = try await Task.detached(priority: .userInitiated) {
                try DissolvePlan(urls)
            }.value
            let folder = plan.folder.url
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "解散文件夹“\(folder.lastPathComponent)”？"
            alert.informativeText = "将全部 \(plan.children.count) 项（包括隐藏项目）移到上一级目录：\n\(folder.deletingLastPathComponent().path)\n重名项目会自动编号。移完后将移除空文件夹，此操作无法通过 RClick 撤销。"
            alert.addButton(withTitle: "取消").keyEquivalent = "\r"
            alert.addButton(withTitle: "解散文件夹").hasDestructiveAction = true
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertSecondButtonReturn else { throw CancellationError() }
            let outputs = try await Task.detached(priority: .userInitiated) {
                try plan.execute()
            }.value
            pending.removeAll { $0.url.path == folder.path || $0.url.path.hasPrefix(folder.path + "/") }
            lastMove.removeAll()
            return outputs
        }
        if id == "cut" {
            let entries = try await Task.detached(priority: .userInitiated) {
                try TransferEngine.prepare(urls)
            }.value
            pending = entries
            return []
        }
        if id == "undo-transfer" {
            guard canUndo else { throw TransferIssue("本次运行中没有可撤销的移动。") }
            let records = lastMove
            let result = await Task.detached(priority: .userInitiated) {
                TransferEngine.undo(records)
            }.value
            let restored = Set(result.done.map { $0.destination.url.path })
            lastMove.removeAll { restored.contains($0.original.url.path) }
            return try result.outputs()
        }
        let moving = id == "paste" || id.hasPrefix("move-")
        let destination: URL
        if id == "paste" {
            guard hasCut else { throw TransferIssue("请先右键剪切文件。") }
            guard urls.count == 1, let dir = urls.first else {
                throw TransferIssue("请在目标文件夹空白处粘贴。")
            }
            destination = dir
        } else {
            guard id.hasPrefix("copy-") || id.hasPrefix("move-") else { throw TransferIssue("无法识别此操作。") }
            let suffix = id.dropFirst(5)
            if suffix == "pick" {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                panel.allowsMultipleSelection = false
                panel.prompt = moving ? "移动到这里" : "复制到这里"
                NSApp.activate(ignoringOtherApps: true)
                guard panel.runModal() == .OK, let dir = panel.url else { throw CancellationError() }
                destination = dir
            } else {
                let names = ["Downloads", "Pictures", "Music", "Movies", "Documents"]
                guard let index = Int(suffix), names.indices.contains(index) else {
                    throw TransferIssue("未找到此目标目录。")
                }
                destination = try TransferEngine.userHome()
                    .appendingPathComponent(names[index], isDirectory: true)
            }
        }
        let cut = id == "paste" ? pending : []
        let result = try await Task.detached(priority: .userInitiated) {
            let entries = try cut.isEmpty ? TransferEngine.prepare(urls) : cut
            return TransferEngine.perform(entries, into: destination, move: moving)
        }.value
        if moving, !result.done.isEmpty {
            let moved = Set(result.done.map { $0.original.url.path })
            pending.removeAll { moved.contains($0.url.path) }
            lastMove = result.done
        }
        return try result.outputs()
    }
}

nonisolated private struct TransferIssue: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// lstat tracks a symbolic link as the selected item, never as its target.
nonisolated private struct TransferIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let created: Int
    let nanos: Int
    let directory: Bool

    init(_ url: URL) throws {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0 else {
            throw TransferIssue("无法访问“\(url.lastPathComponent)”，请检查文件位置和权限。")
        }
        self.init(info)
    }

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        created = info.st_birthtimespec.tv_sec
        nanos = info.st_birthtimespec.tv_nsec
        directory = (info.st_mode & S_IFMT) == S_IFDIR
    }
}

nonisolated private struct TransferEntry: Sendable {
    let url: URL
    let identity: TransferIdentity
    let parent: TransferIdentity

    init(_ input: URL) throws {
        guard input.isFileURL, input.path.hasPrefix("/"), !input.path.contains("\0"),
              !["", "/", ".", ".."].contains(input.lastPathComponent) else {
            throw TransferIssue("不能操作磁盘根目录或无效路径。")
        }
        let dir = input.deletingLastPathComponent().resolvingSymlinksInPath()
        url = dir.appendingPathComponent(input.lastPathComponent, isDirectory: false)
        parent = try TransferIdentity(dir)
        identity = try TransferIdentity(url)
        guard !identity.directory || (identity.device == parent.device && identity != parent) else {
            throw TransferIssue("不支持直接操作挂载点。")
        }
    }

    func verify() throws {
        guard try TransferIdentity(url) == identity,
              try TransferIdentity(url.deletingLastPathComponent()) == parent else {
            throw TransferIssue("“\(url.lastPathComponent)”或所在目录已被替换，请重新选择。")
        }
    }
}

nonisolated private struct TransferChange: Sendable {
    let original: TransferEntry
    let destination: TransferEntry
}

nonisolated private struct TransferResult: Sendable {
    var done: [TransferChange] = []
    var problem: String?
    func outputs() throws -> [URL] {
        if let problem {
            let prefix = done.isEmpty ? "" : "已完成 \(done.count) 项，其余操作已停止。\n"
            throw TransferIssue(prefix + problem)
        }
        return done.map { $0.destination.url }
    }
}

nonisolated private enum TransferEngine {
    // FileManager's homeDirectoryForCurrentUser points inside the app sandbox.
    static func userHome() throws -> URL {
        var record = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 65536)
        return try buffer.withUnsafeMutableBufferPointer { bytes in
            guard getpwuid_r(getuid(), &record, bytes.baseAddress!, bytes.count, &result) == 0,
                  result != nil, let pointer = record.pw_dir, let path = String(validatingCString: pointer),
                  path.hasPrefix("/"), path != "/" else {
                throw TransferIssue("无法读取当前用户的主目录。")
            }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    static func prepare(_ urls: [URL]) throws -> [TransferEntry] {
        guard !urls.isEmpty else { throw TransferIssue("请先选择文件或文件夹。") }
        var visited = Set<String>()
        var entries: [TransferEntry] = []
        for url in urls {
            let item = try TransferEntry(url)
            if visited.insert(item.url.path).inserted { entries.append(item) }
        }
        let directories = Set(entries.filter(\.identity.directory).map { $0.url.path })
        for entry in entries {
            var parent = entry.url.deletingLastPathComponent()
            while parent.path != "/" && !parent.path.isEmpty {
                guard !directories.contains(parent.path) else {
                    throw TransferIssue("不要同时选择文件夹和其中的项目。")
                }
                parent.deleteLastPathComponent()
            }
        }
        return entries
    }

    static func perform(_ entries: [TransferEntry], into folder: URL, move: Bool) -> TransferResult {
        var result = TransferResult()
        do {
            guard folder.isFileURL else { throw TransferIssue("目标不是本地目录。") }
            let directory = folder.resolvingSymlinksInPath()
            let destinationID = try TransferIdentity(directory)
            guard destinationID.directory else { throw TransferIssue("请选取一个文件夹作为目标。") }
            var ancestors: [TransferIdentity] = [destinationID]
            var cursor = directory
            while cursor.path != "/" && !cursor.path.isEmpty {
                cursor.deleteLastPathComponent()
                ancestors.append(try TransferIdentity(cursor))
            }
            let home = try userHome()
            for entry in entries {
                try entry.verify()
                if entry.identity.directory && ancestors.contains(entry.identity) {
                    throw TransferIssue("无法将文件夹复制或移动到自身或其子目录。")
                }
                if move && entry.parent == destinationID {
                    throw TransferIssue("“\(entry.url.lastPathComponent)”已在目标文件夹中。")
                }
                if move && entry.identity.directory &&
                    (entry.url.path == home.path ||
                     entry.url.deletingLastPathComponent().path == "/") {
                    throw TransferIssue("无法移动用户主目录或系统根目录下的文件夹。")
                }
            }
            for entry in entries {
                try entry.verify()
                guard try TransferIdentity(directory) == destinationID else {
                    throw TransferIssue("目标文件夹已变更，操作已停止。")
                }
                let output = try deliver(entry, into: directory, move: move)
                result.done.append(TransferChange(original: entry, destination: try TransferEntry(output)))
            }
        } catch { result.problem = error.localizedDescription }
        return result
    }

    static func undo(_ changes: [TransferChange]) -> TransferResult {
        var result = TransferResult()
        do {
            for change in changes {
                try change.destination.verify()
                let source = change.original
                guard try TransferIdentity(source.url.deletingLastPathComponent()) == source.parent else {
                    throw TransferIssue("原目录已变更，不能安全撤销。")
                }
                var info = stat()
                guard lstat(source.url.path, &info) != 0 && errno == ENOENT else {
                    throw TransferIssue("原位置已有同名项目或不可访问，未覆盖“\(source.url.lastPathComponent)”。")
                }
            }
            for change in changes.reversed() {
                try change.destination.verify()
                let original = change.original
                guard try TransferIdentity(original.url.deletingLastPathComponent()) == original.parent else {
                    throw TransferIssue("原目录已变更，不能安全撤销。")
                }
                guard try exclusiveMove(change.destination.url, to: original.url) else {
                    throw TransferIssue("原位置已被占用，不能撤销。")
                }
                result.done.append(TransferChange(original: change.destination, destination: try TransferEntry(original.url)))
            }
        } catch { result.problem = error.localizedDescription }
        return result
    }

    // Atomic no-replace on the same volume. Foundation handles non-local moves,
    // retaining macOS file metadata and refusing existing destinations.
    private static func exclusiveMove(_ source: URL, to target: URL) throws -> Bool {
        if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return true }
        let code = errno
        if code == EEXIST || code == ENOTEMPTY { return false }
        if code == EXDEV || code == ENOTSUP {
            do {
                try FileManager.default.moveItem(at: source, to: target)
                return true
            } catch let e as CocoaError where e.code == .fileWriteFileExists { return false }
        }
        throw TransferIssue("无法写入“\(target.lastPathComponent)”（\(String(cString: strerror(code)))）。")
    }

    private static func deliver(_ entry: TransferEntry, into directory: URL, move: Bool) throws -> URL {
        let fm = FileManager.default
        var stage: URL?
        defer { if let stage { try? fm.removeItem(at: stage) } }
        let source: URL
        if move { source = entry.url }
        else {
            let sandbox = directory.appendingPathComponent(".rclick-copy-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: sandbox, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            stage = sandbox
            source = sandbox.appendingPathComponent(entry.url.lastPathComponent, isDirectory: false)
            try fm.copyItem(at: entry.url, to: source)
            try entry.verify()
        }
        for index in 1...10000 {
            let name = candidateName(entry, index)
            let target = directory.appendingPathComponent(name, isDirectory: false)
            if try exclusiveMove(source, to: target) { return target }
        }
        throw TransferIssue("目标目录重名项目过多，请改选其他目录。")
    }

    static func candidateName(_ entry: TransferEntry, _ index: Int) -> String {
        if index == 1 { return entry.url.lastPathComponent }
        let ext = entry.identity.directory ? "" : entry.url.pathExtension
        let base = ext.isEmpty ? entry.url.lastPathComponent : entry.url.deletingPathExtension().lastPathComponent
        return "\(base) \(index)" + (ext.isEmpty ? "" : "." + ext)
    }
}

// Keep both directories open throughout the operation. Never recursively delete
// the source, and never replace an existing item, including during rollback.
nonisolated private struct DissolvePlan: Sendable {
    let folder: TransferEntry
    let children: [TransferEntry]

    init(_ urls: [URL]) throws {
        guard urls.count == 1, let url = urls.first else { throw TransferIssue("请选择一个普通文件夹。") }
        let entry = try TransferEntry(url)
        let parent = entry.url.deletingLastPathComponent()
        let home = try TransferEngine.userHome()
        let reserved = ["Desktop", "Downloads", "Pictures", "Movies", "Music", "Documents",
                        "Library", "Applications", "Public", ".Trash"]
        guard entry.identity.directory, parent.path != "/",
              entry.url.path != home.path, !home.path.hasPrefix(entry.url.path + "/"),
              !(parent.path == home.path && reserved.contains(entry.url.lastPathComponent)),
              !["app", "bundle", "framework", "pkg", "appex", "plugin", "photoslibrary"].contains(entry.url.pathExtension.lowercased()),
              (try? entry.url.resourceValues(forKeys: [.isPackageKey]).isPackage) == false
        else { throw TransferIssue("只能解散普通文件夹，不能解散软件包、符号链接、用户主目录或系统保留目录。") }
        let items = try Self.snapshot(entry)
        guard !items.isEmpty else { throw TransferIssue("文件夹为空，无需解散。") }
        folder = entry
        children = items
    }

    private static func snapshot(_ entry: TransferEntry) throws -> [TransferEntry] {
        try entry.verify()
        let contents: [URL]
        do {
            contents = try FileManager.default.contentsOfDirectory(at: entry.url, includingPropertiesForKeys: nil, options: [])
        } catch { throw TransferIssue("无法读取文件夹内容，请检查访问权限。") }
        let entries = try contents.map { try TransferEntry($0) }.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
        guard entries.allSatisfy({ $0.parent == entry.identity && $0.identity.device == entry.identity.device }) else {
            throw TransferIssue("文件夹已更改或包含挂载点，已停止操作。")
        }
        return entries
    }

    func execute() throws -> [URL] {
        let parent = folder.url.deletingLastPathComponent()
        let name = folder.url.lastPathComponent
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let outer = open(parent.path, flags)
        guard outer >= 0 else { throw TransferIssue("无法访问上一级目录，请检查授权。") }
        defer { close(outer) }
        let inner = openat(outer, name, flags)
        guard inner >= 0 else { throw TransferIssue("无法打开所选文件夹，请重新选择。") }
        defer { close(inner) }

        func matches(_ fd: Int32, _ name: String, _ id: TransferIdentity) -> Bool {
            var info = stat()
            return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && TransferIdentity(info) == id
        }
        let current = try Self.snapshot(folder)
        guard matches(outer, ".", folder.parent), matches(inner, ".", folder.identity),
              current.count == children.count, zip(current, children).allSatisfy({
                  $0.url.lastPathComponent == $1.url.lastPathComponent && $0.identity == $1.identity
              }) else { throw TransferIssue("确认期间文件夹内容有变化，请重新选择。") }

        var moved: [(item: TransferEntry, target: String)] = []
        do {
            for item in children {
                let original = item.url.lastPathComponent
                guard matches(outer, name, folder.identity), matches(inner, original, item.identity) else {
                    throw TransferIssue("文件夹或其中的项目已变更。")
                }
                var index = 1
                while true {
                    let target = TransferEngine.candidateName(item, index)
                    if renameatx_np(inner, original, outer, target, UInt32(RENAME_EXCL)) == 0 {
                        moved.append((item, target))
                        break
                    }
                    let number = errno
                    guard (number == EEXIST || number == ENOTEMPTY) && index < 10000 else {
                        throw TransferIssue("无法安全移动“\(original)”，请检查权限、文件名和磁盘支持。")
                    }
                    index += 1
                }
            }
            try folder.verify()
            guard moved.allSatisfy({ matches(outer, $0.target, $0.item.identity) }),
                  matches(outer, name, folder.identity), unlinkat(outer, name, AT_REMOVEDIR) == 0 else {
                throw TransferIssue("文件夹有新内容、项目已变更或无法移除空文件夹。")
            }
        } catch {
            var remaining = 0
            for (item, target) in moved.reversed() {
                guard matches(outer, target, item.identity),
                      renameatx_np(outer, target, inner, item.url.lastPathComponent, UInt32(RENAME_EXCL)) == 0
                else { remaining += 1; continue }
            }
            if remaining > 0 {
                throw TransferIssue("\(error.localizedDescription)\n有 \(remaining) 项未能安全移回，请检查原文件夹及上一级目录。")
            }
            throw TransferIssue(error.localizedDescription + (moved.isEmpty ? "" : "\n已将本次移动的项目全部移回。"))
        }
        return moved.map { parent.appendingPathComponent($0.target, isDirectory: $0.item.identity.directory) }
    }
}

extension LocalTransfer {
    // This entry point only receives a fresh directory from our own extractor.
    nonisolated static func publishExtraction(_ folder: URL) throws {
        do {
            guard !(try FileManager.default.contentsOfDirectory(atPath: folder.path)).isEmpty else { return }
            let plan = try DissolvePlan([folder])
            _ = try plan.execute()
        } catch {
            throw TransferIssue("无法将解压结果全部放到当前目录。已保留解压内容，请检查“" + folder.lastPathComponent + "”及其上级目录。" + error.localizedDescription)
        }
    }
}
