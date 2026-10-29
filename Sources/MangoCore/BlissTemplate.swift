import CryptoKit
import Foundation

/// Bliss OS 模板盘管理。
///
/// 模板模式（MuMu 同款）：用户下载的分发档案 tar 内含
/// manifest.json + 模板 qcow2（预装好系统与中文输入法）+ kernel + initrd.img。
/// 首次使用时把模板 qcow2 复制为该用户的工作盘（数据与模板隔离），
/// 「重置如新」= 删工作盘重新复制，绝不触碰模板本体。
public enum BlissTemplate {
    public struct Manifest: Equatable, Codable {
        public let format: Int
        public let name: String
        public let system: String
        public let srcPath: String
        public let files: [String: String]

        /// 当前支持的档案格式与系统标识
        static let expectedFormat = 1
        static let expectedSystem = "bliss13"
    }

    /// 解包后的模板资产（App Support/templates/unpacked/ 下）
    public struct Assets: Equatable {
        public let templateDisk: URL
        public let kernel: URL
        public let initrd: URL
        public let manifest: Manifest
    }

    public enum TemplateError: LocalizedError, Equatable {
        case archiveNotFound(String)
        case manifestMissing
        case manifestInvalid(String)
        case checksumMismatch(String)
        case unpackFailed(String)

        public var errorDescription: String? {
            switch self {
            case .archiveNotFound(let path):
                return "找不到模板档案：\(path)"
            case .manifestMissing:
                return "模板档案缺少 manifest.json"
            case .manifestInvalid(let detail):
                return "模板 manifest 无效：\(detail)"
            case .checksumMismatch(let file):
                return "文件校验失败（下载损坏？）：\(file)"
            case .unpackFailed(let detail):
                return "模板解包失败：\(detail)"
            }
        }
    }

    /// 分发档案的期望文件名（ImageFetcher 下载后存为此名）
    public static let archiveFileName = "mango-bliss13-v1.tar"

    /// 模板是否已解包就绪（免安装启动路径的门槛；轻量检查，不碰档案）
    public static func isReady(unpackDirectory: URL) -> Bool {
        (try? loadAssets(from: unpackDirectory)) != nil
    }

    /// 从 tar 档案解包并校验 sha256。已解包且校验过则幂等返回。
    /// - Parameters:
    ///   - archiveURL: 分发 tar 路径
    ///   - unpackDirectory: 解包目标目录
    public static func unpack(archiveURL: URL, into unpackDirectory: URL) throws -> Assets {
        let fm = FileManager.default
        let manifestURL = unpackDirectory.appendingPathComponent("manifest.json")

        if let existing = try? loadAssets(from: unpackDirectory) {
            return existing
        }

        guard fm.fileExists(atPath: archiveURL.path) else {
            throw TemplateError.archiveNotFound(archiveURL.path)
        }
        try fm.createDirectory(at: unpackDirectory, withIntermediateDirectories: true)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        p.arguments = ["-xf", archiveURL.path, "-C", unpackDirectory.path]
        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = Pipe()
        try p.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw TemplateError.unpackFailed(String(decoding: errData, as: UTF8.self))
        }

        guard fm.fileExists(atPath: manifestURL.path),
              let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else {
            throw TemplateError.manifestMissing
        }
        guard manifest.format == Manifest.expectedFormat else {
            throw TemplateError.manifestInvalid("format \(manifest.format) ≠ \(Manifest.expectedFormat)")
        }
        guard manifest.system == Manifest.expectedSystem else {
            throw TemplateError.manifestInvalid("system \(manifest.system) ≠ \(Manifest.expectedSystem)")
        }

        // 逐文件 sha256 校验（先校验后使用：坏盘绝不进启动链）
        for (name, expected) in manifest.files {
            let url = unpackDirectory.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else {
                throw TemplateError.checksumMismatch(name)
            }
            let digest = Self.sha256Hex(of: url)
            guard digest == expected.lowercased() else {
                throw TemplateError.checksumMismatch(name)
            }
        }

        guard let assets = try? loadAssets(from: unpackDirectory) else {
            throw TemplateError.manifestInvalid("解包后文件不齐")
        }
        return assets
    }

    static func loadAssets(from directory: URL) throws -> Assets {
        let fm = FileManager.default
        let manifestURL = directory.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: manifestURL.path),
              let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else {
            throw TemplateError.manifestMissing
        }
        let disk = directory.appendingPathComponent("bliss13-template-v1.qcow2")
        let kernel = directory.appendingPathComponent("kernel")
        let initrd = directory.appendingPathComponent("initrd.img")
        guard fm.fileExists(atPath: disk.path),
              fm.fileExists(atPath: kernel.path),
              fm.fileExists(atPath: initrd.path) else {
            throw TemplateError.manifestInvalid("缺 qcow2/kernel/initrd")
        }
        return Assets(templateDisk: disk, kernel: kernel, initrd: initrd, manifest: manifest)
    }

    /// 把模板复制为工作盘（幂等：已存在直接返回）。
    /// 数据隔离的核心：guest 永远只写工作盘，模板只读。
    public static func provisionWorkingDisk(templateDisk: URL, workingDisk: URL) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: workingDisk.path) else { return }
        try fm.copyItem(at: templateDisk, to: workingDisk)
    }

    /// 重置如新：删除工作盘，下次启动时重新从模板复制。
    /// 只删工作盘这一个明确路径，绝不递归其它内容。
    public static func resetWorkingDisk(at workingDisk: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: workingDisk.path) else { return }
        try fm.removeItem(at: workingDisk)
    }

    /// 文件 sha256（流式读取，模板盘数 GB 不能整块进内存）
    static func sha256Hex(of url: URL) -> String {
        guard let stream = InputStream(url: url) else { return "" }
        defer { stream.close() }
        var hasher = SHA256()
        stream.open()
        let bufferSize = 1 << 20
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 { break }
            hasher.update(data: UnsafeRawBufferPointer(start: buffer, count: read))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
