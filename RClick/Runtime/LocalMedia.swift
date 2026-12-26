// RClick Plus · Added or modified by Zdh129 on 2026-12-26 under GPL-3.0. See NOTICE.md.
import Foundation
import CoreGraphics
import ImageIO
import Darwin
import UniformTypeIdentifiers

@MainActor
enum LocalMedia {
    static func run(id: String, urls: [URL]) async throws -> [URL] {
        try await Task.detached(priority: .userInitiated) {
            try MediaWorker.run(id, urls)
        }.value
    }
}

private nonisolated struct MediaError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private nonisolated enum MediaWorker {
    static var fm: FileManager { .default }

    static func run(_ id: String, _ urls: [URL]) throws -> [URL] {
        guard !urls.isEmpty else { throw MediaError("请先选择文件或文件夹。") }
        var results: [URL] = []
        do {
            for url in urls {
                let flags = try url.resourceValues(forKeys: [.isSymbolicLinkKey,.isRegularFileKey,.isDirectoryKey])
                guard url.isFileURL, flags.isSymbolicLink != true, flags.isDirectory == true || flags.isRegularFile == true else {
                    throw MediaError("不支持符号链接或特殊文件。")
                }
            }
            if id == "zip-pack" || id == "7z-pack" {
                let ext = id == "zip-pack" ? "zip" : "7z"
                let first = urls[0]
                let name = urls.count > 1 ? "归档" : (isDir(first) ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent)
                return [try staged(first, name, ext) { try pack(urls, $0, ext) }]
            }
            for url in urls {
                if id == "archive-unpack" {
                    guard !isDir(url) else { throw MediaError("请选中压缩文件后解压。") }
                    results.append(try staged(url, url.deletingPathExtension().lastPathComponent, "") { try unpack(url, $0) })
                } else {
                    let inputs: [URL]
                    if isDir(url) {
                        inputs = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]).filter {
                            let v = try $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                            return v.isRegularFile == true && v.isSymbolicLink != true && UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true
                        }
                        guard !inputs.isEmpty else { throw MediaError("文件夹中未找到可转换的图片。") }
                    } else { inputs = [url] }
                    for item in inputs {
                        results.append(try autoreleasepool { try image(id, item) })
                    }
                }
            }
            return results
        } catch {
            let partial = results.isEmpty ? "" : "已完成 \(results.count) 项，结果保留在原目录。"
            throw MediaError(partial + "操作失败。" + error.localizedDescription)
        }
    }

    static func isDir(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    // Stage beside the destination and atomically publish without replacing any existing name.
    static func staged(_ source: URL, _ base: String, _ ext: String, write: (URL) throws -> Void) throws -> URL {
        let dir = source.deletingLastPathComponent()
        let stage = dir.appendingPathComponent(".rc-media-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let temp = stage.appendingPathComponent("result" + (ext.isEmpty ? "" : "." + ext))
        try write(temp)
        for n in 1...10000 {
            let name = (base.isEmpty ? "未命名" : base) + (n == 1 ? "" : " \(n)") + (ext.isEmpty ? "" : "." + ext)
            let out = dir.appendingPathComponent(name)
            if renamex_np(temp.path, out.path, UInt32(RENAME_EXCL)) == 0 { return out }
            let code = errno
            guard code == EEXIST else { throw MediaError("保存失败，请检查目录权限及剩余空间。错误码 \(code)。") }
        }
        throw MediaError("同名文件过多，请更换目录。")
    }

    // All file access stays inside the main application and its security-scoped grants.
    // Each input is opened relative to its already-validated parent, without following links.
    static func pack(_ urls: [URL], _ to: URL, _ ext: String) throws {
        guard let lib = dlopen("/usr/lib/libarchive.2.dylib", RTLD_NOW | RTLD_LOCAL) else {
            throw MediaError("无法载入系统压缩组件。")
        }
        defer { dlclose(lib) }
        typealias P = OpaquePointer
        typealias Status = @convention(c) (P) -> Int32
        typealias Create = @convention(c) () -> P?
        func sym<T>(_ name: String, _: T.Type) throws -> T {
            guard let p = dlsym(lib, name) else { throw MediaError("系统缺少所需的压缩接口。") }
            return unsafeBitCast(p, to: T.self)
        }
        let create = try sym("archive_write_new", Create.self)
        let free = try sym("archive_write_free", Status.self)
        let setFormat = try sym(ext == "7z" ? "archive_write_set_format_7zip" : "archive_write_set_format_zip", Status.self)
        let begin = try sym("archive_write_open_filename", (@convention(c) (P, UnsafePointer<CChar>) -> Int32).self)
        let finish = try sym("archive_write_close", Status.self)
        let details = try sym("archive_error_string", (@convention(c) (P) -> UnsafePointer<CChar>?).self)
        let entryNew = try sym("archive_entry_new", Create.self)
        let entryFree = try sym("archive_entry_free", (@convention(c) (P) -> Void).self)
        let setName = try sym("archive_entry_set_pathname_utf8", (@convention(c) (P, UnsafePointer<CChar>) -> Void).self)
        let setSize = try sym("archive_entry_set_size", (@convention(c) (P, Int64) -> Void).self)
        let setMode = try sym("archive_entry_set_mode", (@convention(c) (P, mode_t) -> Void).self)
        let setTime = try sym("archive_entry_set_mtime", (@convention(c) (P, Int, Int) -> Void).self)
        let header = try sym("archive_write_header", (@convention(c) (P, P) -> Int32).self)
        let writeData = try sym("archive_write_data", (@convention(c) (P, UnsafeRawPointer, Int) -> Int).self)
        let endEntry = try sym("archive_write_finish_entry", Status.self)
        guard let archive = create() else { throw MediaError("无法初始化压缩组件。") }
        defer { _ = free(archive) }
        func failure(_ message: String) -> MediaError {
            guard let reason = details(archive), let text = String(validatingCString: reason) else { return MediaError(message) }
            return MediaError(message + "（" + String(text.prefix(250)) + "）")
        }
        guard setFormat(archive) == 0 else { throw failure("系统不支持该压缩格式。") }
        if ext == "zip" {
            typealias CStr = UnsafePointer<CChar>
            let option = try sym("archive_write_set_format_option", (@convention(c) (P, CStr, CStr, CStr) -> Int32).self)
            guard option(archive, "zip", "hdrcharset", "UTF-8") == 0 else { throw failure("无法启用 ZIP 中文文件名。") }
        }
        guard begin(archive, to.path) == 0 else { throw failure("不能创建压缩包，请检查所在文件夹的写入权限。") }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 131072, alignment: 16)
        defer { buffer.deallocate() }
        var count = 0
        let stagingName = to.deletingLastPathComponent().lastPathComponent

        func append(_ parent: Int32, _ path: String, as name: String, depth: Int) throws {
            try Task.checkCancellation()
            count += 1
            guard count <= 100_000, depth < 128 else { throw MediaError("文件数量过多或目录嵌套太深，请分批压缩。") }
            guard !name.hasPrefix("/"), !name.contains(":"), !name.contains("\\"),
                  !name.split(separator: "/").contains("..") else { throw MediaError("文件名称不受支持，请先重命名。") }
            var before = stat()
            guard fstatat(parent, path, &before, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw MediaError("无法读取「\(name)」，请检查权限。")
            }
            let kind = Int(before.st_mode & S_IFMT)
            guard kind == S_IFDIR || kind == S_IFREG else {
                throw MediaError("无法压缩符号链接或特殊文件「\(name)」。")
            }
            let directory = kind == S_IFDIR
            let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (directory ? O_DIRECTORY : 0)
            let fd = openat(parent, path, flags)
            guard fd >= 0 else { throw MediaError("无法打开「\(name)」，请检查读取权限。") }
            defer { Darwin.close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_ino == before.st_ino, info.st_dev == before.st_dev,
                  Int(info.st_mode & S_IFMT) == kind else { throw MediaError("压缩时原项目已更改，请重试。") }
            guard let entry = entryNew() else { throw MediaError("内存不足，无法添加项目。") }
            defer { entryFree(entry) }
            setName(entry, directory ? name + "/" : name)
            setMode(entry, mode_t(kind) | (info.st_mode & 0o777))
            setSize(entry, directory ? 0 : info.st_size)
            setTime(entry, info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
            guard header(archive, entry) == 0 else { throw failure("目录条目写入失败。") }
            if !directory {
                var remaining = info.st_size
                while remaining > 0 {
                    try Task.checkCancellation()
                    let readCount = Darwin.read(fd, buffer, Int(min(131072, remaining)))
                    if readCount < 0 && errno == EINTR { continue }
                    guard readCount > 0 else { throw MediaError("读取「\(name)」失败，文件可能已经更改。") }
                    var offset = 0
                    while offset < readCount {
                        let n = writeData(archive, buffer.advanced(by: offset), readCount - offset)
                        guard n > 0 else { throw failure("压缩数据写入失败，请检查可用空间。") }
                        offset += n
                    }
                    remaining -= Int64(readCount)
                }
            }
            guard endEntry(archive) == 0 else { throw failure("压缩项目写入失败。") }
            if directory {
                let copy = dup(fd)
                guard copy >= 0 else { throw MediaError("文件夹层级过深。") }
                guard let dir = fdopendir(copy) else { Darwin.close(copy); throw MediaError("无法查看「\(name)」的内容。") }
                defer { closedir(dir) }
                while true {
                    errno = 0
                    guard let item = readdir(dir) else {
                        guard errno == 0 else { throw MediaError("读取文件夹「\(name)」失败。") }
                        break
                    }
                    let child = withUnsafeBytes(of: item.pointee.d_name) { raw in
                        String(bytes: raw.prefix(Int(item.pointee.d_namlen)), encoding: .utf8)
                    }
                    guard let child, !child.isEmpty else { throw MediaError("无法读取此文件夹中的文件名。") }
                    if child == "." || child == ".." { continue }
                    guard child != stagingName else { throw MediaError("请勿同时选择父目录和其中的子项目。") }
                    try append(fd, child, as: name + "/" + child, depth: depth + 1)
                }
            }
        }
        var names = Set<String>()
        for url in urls {
            let name = url.lastPathComponent
            guard name != "/", !name.isEmpty, name != ".", names.insert(name.lowercased()).inserted else {
                throw MediaError("有同名项目或根目录，请分开压缩。")
            }
            guard !to.standardizedFileURL.path.hasPrefix(url.standardizedFileURL.path + "/") else {
                throw MediaError("请勿同时选择父目录和其中的子项目。")
            }
            try append(AT_FDCWD, url.path, as: name, depth: 1)
        }
        guard finish(archive) == 0 else { throw failure("无法完成压缩，请检查剩余磁盘空间。") }
    }

    // Read entries from macOS libarchive. Never hand archive paths to a shell or a disk extractor.
    // Only private, newly created directories and ordinary files may be produced.
    static func unpack(_ file: URL, _ out: URL) throws {
        guard let lib = dlopen("/usr/lib/libarchive.2.dylib", RTLD_NOW | RTLD_LOCAL) else { throw MediaError("无法载入系统解压组件。") }
        defer { dlclose(lib) }
        typealias P = OpaquePointer
        typealias Status = @convention(c) (P) -> Int32
        typealias Path = @convention(c) (P) -> UnsafePointer<CChar>?
        func sym<T>(_ name: String, _: T.Type) throws -> T {
            guard let p = dlsym(lib,name) else { throw MediaError("系统缺少解压接口。") }
            return unsafeBitCast(p, to: T.self)
        }
        let create = try sym("archive_read_new", (@convention(c) () -> P?).self)
        let free = try sym("archive_read_free", Status.self)
        let length = try sym("archive_entry_size", (@convention(c) (P) -> Int64).self)
        let openFile = try sym("archive_read_open_filename", (@convention(c) (P, UnsafePointer<CChar>, Int) -> Int32).self)
        let next = try sym("archive_read_next_header", (@convention(c) (P, UnsafeMutablePointer<P?>) -> Int32).self)
        let name = try sym("archive_entry_pathname_utf8", Path.self)
        let localName = try sym("archive_entry_pathname", Path.self)
        let link = try sym("archive_entry_symlink", Path.self)
        let hard = try sym("archive_entry_hardlink", Path.self)
        let type = try sym("archive_entry_filetype", (@convention(c) (P) -> UInt16).self)
        let read = try sym("archive_read_data", (@convention(c) (P, UnsafeMutableRawPointer, Int) -> Int).self)
        guard let a = create() else { throw MediaError("无法初始化解压组件。") }
        defer { _ = free(a) }
        // Restrict readers to ordinary archives and native decompressors.
        for codec in ["format_zip","format_7zip","format_tar","format_rar","format_rar5","filter_gzip","filter_bzip2","filter_xz"] {
            let register = try sym("archive_read_support_" + codec, Status.self)
            _ = register(a)
        }
        let bad = MediaError("压缩包损坏、加密或格式不受支持。")
        guard openFile(a, file.path, 65536) == 0 else { throw bad }
        try fm.createDirectory(at: out, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let unsafe = MediaError("压缩包包含不安全的路径、链接或特殊文件，已停止解压。")
        var count = 0, total = 0
        let freeBytes = try? out.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        let budget = min(32 * 1024 * 1024 * 1024, max(0, (freeBytes ?? Int.max) - 64 * 1024 * 1024))
        let tooLarge = MediaError("压缩包展开后会超过可用空间或单次 32 GiB 上限。")
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 131072, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            var entry: P?
            let result = next(a, &entry)
            if result == 1 { break }
            guard result == 0, let entry, let c = name(entry) ?? localName(entry), let path = String(validatingCString: c) else { throw bad }
            let parts = path.split(separator: "/").filter { $0 != "." }
            let kind = Int(type(entry))
            guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains(":"), !parts.contains(".."),
                  parts.count < 128, link(entry) == nil, hard(entry) == nil, kind == S_IFDIR || kind == S_IFREG else { throw unsafe }
            if parts.isEmpty && kind == S_IFDIR { continue }
            guard !parts.isEmpty else { throw unsafe }
            count += 1
            guard count <= 100_000 else { throw MediaError("压缩包内的项目过多。") }
            let target = parts.reduce(out) { $0.appendingPathComponent(String($1)) }
            let folder = kind == S_IFDIR ? target : target.deletingLastPathComponent()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if kind == S_IFDIR { continue }
            guard length(entry) <= Int64(budget - total) else { throw tooLarge }
            let fd = Darwin.open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw MediaError("解压时存在同名文件或无法写入。") }
            let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? f.close() }
            while true {
                let n = read(a,buffer,131072)
                guard n >= 0 else { throw bad }
                if n == 0 { break }
                total += n
                guard total <= budget else { throw tooLarge }
                try f.write(contentsOf: Data(bytesNoCopy: buffer, count: n, deallocator: .none))
            }
        }
    }

    static func image(_ id: String, _ url: URL) throws -> URL {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0,
              let info = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw MediaError("无法读取图片「\(url.lastPathComponent)」。") }
        let icon = ["img-icns","img-mac-icons","img-ios-icons"].contains(id)
        if !icon && width > 80_000_000 / height { throw MediaError("图片超过八千万像素，请先缩小。") }
        // The menu turns still images into single images. Do not silently drop animated frames.
        if CGImageSourceGetCount(src) > 1, let format = CGImageSourceGetType(src) as String?,
           ["com.compuserve.gif", "org.webmproject.webp", "public.png", "public.heics"].contains(format) {
            throw MediaError("暂不支持多帧动图，请先导出单张静态图。")
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true, kCGImageSourceCreateThumbnailWithTransform:true, kCGImageSourceThumbnailMaxPixelSize:icon ? 1024 : max(width,height)]
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary) else { throw MediaError("图片解码失败。") }
        let base = url.deletingPathExtension().lastPathComponent
        if icon {
            let ext = id == "img-icns" ? "icns" : (id == "img-mac-icons" ? "iconset" : "appiconset")
            return try staged(url,base,ext) { dest in
                if id == "img-ios-icons" { try iosSet(bitmap, dest); return }
                // ICNS consists of a big-endian length header and named image chunks.
                // Both Retina and standard-density representations use lossless PNG data.
                let reps: [(Int, Int, String)] = [
                    (16,1,"icp4"), (16,2,"ic11"), (32,1,"icp5"), (32,2,"ic12"),
                    (128,1,"ic07"), (128,2,"ic13"), (256,1,"ic08"), (256,2,"ic14"),
                    (512,1,"ic09"), (512,2,"ic10")
                ]
                if id == "img-mac-icons" {
                    try fm.createDirectory(at: dest, withIntermediateDirectories: false)
                    for (pt, scale, _) in reps {
                        let file = "icon_\(pt)x\(pt)" + (scale == 2 ? "@2x" : "") + ".png"
                        try save(draw(bitmap, pt * scale, false), .png, dest.appendingPathComponent(file))
                    }
                    return
                }
                func header(_ type: String, _ payloadSize: Int) -> Data {
                    var size = UInt32(payloadSize + 8).bigEndian
                    var bytes = Data(type.utf8)
                    withUnsafeBytes(of: &size) { bytes.append(contentsOf: $0) }
                    return bytes
                }
                var body = Data()
                for (pt, scale, code) in reps {
                    let data = NSMutableData()
                    guard let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
                        throw MediaError("系统无法建立图标编码器。")
                    }
                    CGImageDestinationAddImage(encoder, try draw(bitmap, pt * scale, false), nil)
                    guard CGImageDestinationFinalize(encoder) else { throw MediaError("生成 ICNS 图标失败。") }
                    body.append(header(code, data.length))
                    body.append(data as Data)
                }
                try (header("icns", body.count) + body).write(to: dest, options: .withoutOverwriting)
            }
        }
        let types: [String: UTType] = ["img-png": .png, "img-jpeg": .jpeg, "img-heic": .heic, "img-webp": .webP]
        guard let type = types[id], let ext = type.preferredFilenameExtension else { throw MediaError("未知的图片格式。") }
        return try staged(url,base,ext) { dest in
            if type == .webP { try webp(bitmap, dest); return }
            try save(type == .jpeg ? draw(bitmap,nil,true) : bitmap, type, dest)
        }
    }

    static func draw(_ image: CGImage, _ size: Int?, _ white: Bool) throws -> CGImage {
        let w = size ?? image.width, h = size ?? image.height
        guard let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: (white ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast).rawValue)
        else { throw MediaError("无法分配图片缓冲区。") }
        let rect = CGRect(x:0,y:0,width:w,height:h)
        if white { ctx.setFillColor(gray:1,alpha:1); ctx.fill(rect) } else { ctx.clear(rect) }
        let ratio = min(CGFloat(w)/CGFloat(image.width),CGFloat(h)/CGFloat(image.height))
        let x = CGFloat(image.width)*ratio, y = CGFloat(image.height)*ratio
        ctx.interpolationQuality = .high
        ctx.draw(image,in:CGRect(x:(CGFloat(w)-x)/2,y:(CGFloat(h)-y)/2,width:x,height:y))
        guard let out = ctx.makeImage() else { throw MediaError("生成图片失败。") }
        return out
    }

    static func save(_ image: CGImage, _ type: UTType, _ url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL,type.identifier as CFString,1,nil) else { throw MediaError("系统不支持此输出格式。") }
        CGImageDestinationAddImage(dest,image,[kCGImageDestinationLossyCompressionQuality:0.93] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw MediaError("图片编码失败，请检查尺寸和格式。") }
    }

    static func iosSet(_ image: CGImage, _ folder: URL) throws {
        try fm.createDirectory(at: folder,withIntermediateDirectories:false)
        var icons = [[String:String]]()
        var rendered = Set<Int>()
        for (idiom,sizes,scales) in [("iphone",[20.0,29,40,60],[2,3]),("ipad",[20.0,29,40,76],[1,2]),("ipad",[83.5],[2]),("ios-marketing",[1024.0],[1])] {
            for size in sizes {
                for scale in scales {
                    let px = Int(size * Double(scale)), label = String(format:"%g",size)
                    let file = "Icon-\(px).png"
                    if rendered.insert(px).inserted {
                        try save(draw(image,px,true),.png,folder.appendingPathComponent(file))
                    }
                    icons.append(["size":"\(label)x\(label)","scale":"\(scale)x","idiom":idiom,"filename":file])
                }
            }
        }
        let json: [String:Any] = ["images":icons,"info":["version":1,"author":"xcode"]]
        try JSONSerialization.data(withJSONObject:json,options:[.prettyPrinted,.sortedKeys]).write(to:folder.appendingPathComponent("Contents.json"))
    }

    static func webp(_ image: CGImage, _ dest: URL) throws {
        let w = image.width, h = image.height
        guard w <= 16383 && h <= 16383 else { throw MediaError("WebP 每边上限为 16383 像素。") }
        guard let path = Bundle.main.privateFrameworksURL?.appendingPathComponent("libwebp.7.dylib"),
              let lib = dlopen(path.path,RTLD_NOW | RTLD_LOCAL) else { throw MediaError("未找到应用内的 WebP 编码组件。") }
        defer { dlclose(lib) }
        typealias Encode = @convention(c)(UnsafePointer<UInt8>,Int32,Int32,Int32,UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>) -> Int
        typealias Release = @convention(c)(UnsafeMutableRawPointer) -> Void
        guard let ep = dlsym(lib,"WebPEncodeLosslessRGBA"), let fp = dlsym(lib,"WebPFree") else { throw MediaError("WebP 组件不完整。") }
        let encode = unsafeBitCast(ep,to:Encode.self), release = unsafeBitCast(fp,to:Release.self)
        guard let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            let bytes = ctx.data?.assumingMemoryBound(to:UInt8.self) else { throw MediaError("无法分配 WebP 缓冲区。") }
        ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        try withExtendedLifetime(ctx) {
            for offset in stride(from:0,to:w*h*4,by:4) {
                let a = Int(bytes[offset+3])
                if a > 0 && a < 255 {
                    for i in offset...(offset+2) {
                        bytes[i] = UInt8(clamping:(Int(bytes[i])*255+a/2)/a)
                    }
                }
            }
            var output: UnsafeMutablePointer<UInt8>?
            let n = encode(bytes,Int32(w),Int32(h),Int32(w*4),&output)
            guard n > 0, let output else { throw MediaError("WebP 编码失败。") }
            defer { release(output) }
            try Data(bytesNoCopy:output,count:n,deallocator:.none).write(to:dest)
        }
    }
}
