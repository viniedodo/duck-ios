import Crypto
import Foundation
#if canImport(Compression)
import Compression
#endif

/// 上游 `firmware_packages.PreparedFirmware`：只接受内层 `Microduck-Robotd-FT6-R17.tar.gz`
/// SHA-256 与本版中控清单一致的 ZIP。App 不随包 30 MiB 固件，用户需从文件选择 ZIP。
public enum FirmwarePackage {
    public static let maxZipBytes = 64 * 1024 * 1024
    public static let maxArchiveBytes = 40 * 1024 * 1024
    public static let maxEntries = 1024
    public static let archiveName = UpstreamRelease.archiveName
    public static let expectedSHA256 = UpstreamRelease.servicePackageSHA256

    public enum Error: Swift.Error, Equatable, CustomStringConvertible {
        case message(String)
        public var description: String { switch self { case .message(let s): return s } }
    }

    public struct Info: Equatable, Sendable {
        public var verified: Bool
        public var build: String
        public var consoleVersion: String
        public var officialVersion: String
        public var sha256: String
        public var bytes: Int
        public var name: String
        /// 与网页 `upgrade-service.firmware` 相同：本地包用 64 位小写 hex（这里就是内层 tar.gz 的 SHA-256）。
        public var token: String { sha256 }
    }

    public static let officialIdentity = Info(
        verified: true,
        build: UpstreamRelease.serviceBuild,
        consoleVersion: UpstreamRelease.consoleVersion,
        officialVersion: UpstreamRelease.officialVersion,
        sha256: expectedSHA256,
        bytes: 0,
        name: archiveName
    )

    public static func isValidZipName(_ name: String) -> Bool {
        let base = (name as NSString).lastPathComponent
        return base == name && name.lowercased().hasSuffix(".zip") && name.count <= 180 && !name.isEmpty
    }

    /// 在内存中打开 ZIP，找到唯一的本版 R17 固件包并校验 SHA-256。不执行包内任何代码。
    public static func inspect(zip data: Data, fileName: String) throws -> (info: Info, archive: Data) {
        if !isValidZipName(fileName) { throw Error.message("请选择本版固件 ZIP 或完整中控 ZIP") }
        if data.isEmpty || data.count > maxZipBytes { throw Error.message("固件 ZIP 上限 64 MiB") }
        let entries: [ZipEntry]
        do { entries = try ZipReader.entries(in: data) } catch {
            throw Error.message("无法读取固件 ZIP：\(error)")
        }
        if entries.count > maxEntries { throw Error.message("ZIP 中必须包含唯一的本版 R17 固件包") }
        let candidates = entries.filter { ($0.name as NSString).lastPathComponent == archiveName }
        if candidates.count != 1 { throw Error.message("ZIP 中必须包含唯一的本版 R17 固件包") }
        let entry = candidates[0]
        if entry.encrypted { throw Error.message("固件包长度或加密格式不受支持") }
        if entry.uncompressedSize <= 0 || entry.uncompressedSize > maxArchiveBytes {
            throw Error.message("固件包长度或加密格式不受支持")
        }
        let payload: Data
        do { payload = try ZipReader.extract(entry, from: data) } catch {
            throw Error.message("无法读取固件 ZIP：\(error)")
        }
        if payload.count != entry.uncompressedSize {
            throw Error.message("固件包长度或加密格式不受支持")
        }
        let digest = sha256Hex(payload)
        if digest != expectedSHA256 {
            throw Error.message("本地固件与本版中控不匹配，未刷入。请使用 v\(UpstreamRelease.consoleVersion) 配套包")
        }
        let info = Info(verified: true, build: UpstreamRelease.serviceBuild,
                        consoleVersion: UpstreamRelease.consoleVersion,
                        officialVersion: UpstreamRelease.officialVersion,
                        sha256: digest, bytes: payload.count, name: fileName)
        return (info, payload)
    }

    /// 上游 `staging_upload.py` 的接收端 Python（一字不改），路径必须是本次 mktemp 目录下的 `package.tar.gz`。
    public static let uploadReceiver = "import sys,os,hashlib,json; p=sys.argv[1]; n=int(sys.argv[2]); f=open(p,'xb'); h=hashlib.sha256(); left=n\nwhile left:\n b=sys.stdin.buffer.read(min(left,65536))\n if not b: raise RuntimeError('upload incomplete')\n f.write(b); h.update(b); left-=len(b)\nf.flush(); os.fsync(f.fileno()); f.close(); print(json.dumps({'bytes':n,'sha256':h.hexdigest()}))"

    public static func isValidStagingDirectory(_ path: String) -> Bool {
        let r = try? NSRegularExpression(pattern: "^/tmp/microduck-upgrade-[A-Za-z0-9]{12}$")
        let n = path.utf16.count
        return r?.firstMatch(in: path, range: NSRange(location: 0, length: n)) != nil
    }

    public static func isValidStagingArchive(_ path: String) -> Bool {
        let r = try? NSRegularExpression(pattern: "^/tmp/microduck-upgrade-[A-Za-z0-9]{12}/package\\.tar\\.gz$")
        let n = path.utf16.count
        return r?.firstMatch(in: path, range: NSRange(location: 0, length: n)) != nil
    }

    public static func mktempCommand(withPassword: Bool) -> String {
        ManageStdin.privilegedCommand(inner: ["mktemp", "-d", "/tmp/microduck-upgrade-XXXXXXXXXXXX"], withPassword: withPassword)
    }

    public static func uploadCommand(remotePath: String, size: Int, withPassword: Bool) -> String {
        ManageStdin.privilegedCommand(
            inner: ["python3", "-c", uploadReceiver, remotePath, String(size)],
            withPassword: withPassword
        )
    }

    public static func extractCommand(archive: String, directory: String, withPassword: Bool) -> String {
        ManageStdin.privilegedCommand(inner: ["tar", "-xzf", archive, "-C", directory], withPassword: withPassword)
    }

    public static func installCommand(directory: String, withPassword: Bool) -> String {
        let script = directory + "/Microduck-Robotd-FT6-R17/service.sh"
        return ManageStdin.privilegedCommand(inner: ["/bin/bash", script, "reset-models"], withPassword: withPassword)
    }

    public static func cleanupCommand(directory: String, withPassword: Bool) -> String {
        ManageStdin.privilegedCommand(inner: ["/bin/rm", "-rf", "--", directory], withPassword: withPassword)
    }

    /// 上游安装脚本行：`[固件安装 / 步骤] 开始|成功|失败|提示 · 详情`
    public static func parseInstallLine(_ line: String) -> (step: String, status: String, detail: String)? {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let r = try? NSRegularExpression(pattern: "^\\[固件安装 / ([^\\]]+)\\] (开始|成功|失败|提示) · (.*)$"),
              let m = r.firstMatch(in: t, range: NSRange(location: 0, length: t.utf16.count)),
              let s1 = Range(m.range(at: 1), in: t),
              let s2 = Range(m.range(at: 2), in: t),
              let s3 = Range(m.range(at: 3), in: t) else { return nil }
        return (String(t[s1]), String(t[s2]), String(t[s3]))
    }

    public static func sha256Hex(_ data: Data) -> String {
        // Use Crypto from the package via a tiny wrapper in RemoteCommands? Keep a local implementation
        // that doesn't add a new dependency surface: we already depend on Crypto.
        SHA256Hex.digest(data)
    }
}

struct ZipEntry {
    var name: String
    var method: UInt16
    var encrypted: Bool
    var compressedSize: Int
    var uncompressedSize: Int
    var dataOffset: Int
}

enum ZipReader {
    struct ZipError: Error { var message: String }

    static func entries(in data: Data) throws -> [ZipEntry] {
        guard data.count >= 22 else { throw ZipError(message: "ZIP 过短") }
        // Find EOCD (no zip64; official packages are far below 4 GiB).
        var eocd = -1
        let minStart = max(0, data.count - 22 - 65535)
        if data.count >= 22 {
            var i = data.count - 22
            while i >= minStart {
                if data[i] == 0x50 && data[i+1] == 0x4b && data[i+2] == 0x05 && data[i+3] == 0x06 {
                    eocd = i
                    break
                }
                if i == 0 { break }
                i -= 1
            }
        }
        guard eocd >= 0 else { throw ZipError(message: "找不到 ZIP 目录") }
        func u16(_ o: Int) -> UInt16 { UInt16(data[o]) | UInt16(data[o+1]) << 8 }
        func u32(_ o: Int) -> UInt32 { UInt32(u16(o)) | UInt32(u16(o+2)) << 16 }
        let total = Int(u16(eocd + 10))
        let cdOff = Int(u32(eocd + 16))
        var offset = cdOff
        var list: [ZipEntry] = []
        for _ in 0..<total {
            guard offset + 46 <= data.count, u32(offset) == 0x02014b50 else { throw ZipError(message: "目录损坏") }
            let flags = u16(offset + 8)
            let method = u16(offset + 10)
            let comp = Int(u32(offset + 20))
            let uncomp = Int(u32(offset + 24))
            let nameLen = Int(u16(offset + 28))
            let extraLen = Int(u16(offset + 30))
            let commentLen = Int(u16(offset + 32))
            let localOff = Int(u32(offset + 42))
            guard offset + 46 + nameLen <= data.count else { throw ZipError(message: "目录损坏") }
            let name = String(data: data[offset+46..<offset+46+nameLen], encoding: .utf8)
                ?? String(decoding: data[offset+46..<offset+46+nameLen], as: UTF8.self)
            list.append(ZipEntry(name: name, method: method, encrypted: flags & 1 != 0,
                                 compressedSize: comp, uncompressedSize: uncomp, dataOffset: localOff))
            offset += 46 + nameLen + extraLen + commentLen
        }
        return list
    }

    static func extract(_ entry: ZipEntry, from data: Data) throws -> Data {
        if entry.encrypted { throw ZipError(message: "加密条目") }
        func u16(_ o: Int) -> UInt16 { UInt16(data[o]) | UInt16(data[o+1]) << 8 }
        func u32(_ o: Int) -> UInt32 { UInt32(u16(o)) | UInt32(u16(o+2)) << 16 }
        let lo = entry.dataOffset
        guard lo + 30 <= data.count, u32(lo) == 0x04034b50 else { throw ZipError(message: "本地头损坏") }
        let nameLen = Int(u16(lo + 26))
        let extraLen = Int(u16(lo + 28))
        let start = lo + 30 + nameLen + extraLen
        let end = start + entry.compressedSize
        guard end <= data.count else { throw ZipError(message: "压缩数据不完整") }
        let slice = data[start..<end]
        if entry.method == 0 {
            return Data(slice)
        }
        if entry.method == 8 {
            return try inflate(Data(slice), uncompressed: entry.uncompressedSize)
        }
        throw ZipError(message: "不支持的压缩方法")
    }

    static func inflate(_ src: Data, uncompressed: Int) throws -> Data {
#if canImport(Compression)
        var dest = Data(count: uncompressed)
        let n = dest.withUnsafeMutableBytes { db in
            src.withUnsafeBytes { sb in
                compression_decode_buffer(db.bindMemory(to: UInt8.self).baseAddress!, uncompressed,
                                          sb.bindMemory(to: UInt8.self).baseAddress!, src.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        // Raw deflate (ZIP method 8) has no zlib header; try again with a zlib wrapper if needed.
        if n == uncompressed { return dest }
        // compression_decode_buffer with COMPRESSION_ZLIB expects raw DEFLATE (no zlib header) on Apple.
        if n > 0 && n <= uncompressed { return dest.prefix(n) }
        throw ZipError(message: "解压失败")
#else
        throw ZipError(message: "本平台无法解压 deflate ZIP，请使用未压缩（STORE）条目或在 macOS/iOS 上打开")
#endif
    }
}

enum SHA256Hex {
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
