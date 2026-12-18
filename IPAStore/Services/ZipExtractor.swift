import Foundation
import Compression

/// 纯 Swift 实现的 IPA 解压器: 把 IPA 内的 Payload/<App>.app 解包到指定目录。
/// 用于直连 iDroid 安装守护进程的收件箱协议 (守护进程只接受解包后的应用目录)。
/// 解压使用系统 Compression 框架的流式 inflate, 逐条校验 CRC32 与声明大小,
/// 拒绝路径穿越条目, 防止解压炸弹。
enum ZipExtractor {

    enum ZipError: LocalizedError {
        case appDirectoryNotFound
        case entryCorrupted(String)
        case unsupportedCompression(String)
        case checksumMismatch(String)
        case decompressionFailed(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .appDirectoryNotFound:
                return "IPA 中找不到应用包目录"
            case .entryCorrupted(let name):
                return "IPA 内条目损坏: \(name)"
            case .unsupportedCompression(let name):
                return "IPA 内条目使用了不支持的压缩方式: \(name)"
            case .checksumMismatch(let name):
                return "IPA 内条目校验失败 (CRC32 不符): \(name)"
            case .decompressionFailed(let name):
                return "IPA 内条目解压失败: \(name)"
            case .writeFailed(let name):
                return "写入解压文件失败: \(name)"
            }
        }
    }

    // MARK: - 对外接口

    /// 把 `appDirectory` (形如 "Payload/Example.app") 下的全部条目解包到
    /// destination 目录, 解包结果为 destination/<Example.app>/...。
    static func extractApp(from ipaURL: URL,
                           appDirectory: String,
                           into destination: URL) throws {
        let allEntries = try ZipInspector.detailedEntries(at: ipaURL)
        let prefix = appDirectory + "/"

        // 先确认应用包目录在 IPA 中真实存在
        guard allEntries.contains(where: { $0.name.hasPrefix(prefix) }) else {
            throw ZipError.appDirectoryNotFound
        }

        let fileManager = FileManager.default
        var extracted = 0

        for entry in allEntries {
            guard entry.name.hasPrefix(prefix) else { continue }
            // 目录条目无需单独创建, 写文件时自动补全父目录
            guard !entry.name.hasSuffix("/") else { continue }

            let relativePath = String(entry.name.dropFirst(prefix.count))
            try validateRelativePath(relativePath, entryName: entry.name)

            let target = destination
                .appendingPathComponent(appDirectory, isDirectory: true)
                .appendingPathComponent(relativePath)

            let data = try extractEntry(entry, from: ipaURL)
            let parent = target.deletingLastPathComponent()
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            if !fileManager.createFile(atPath: target.path, contents: data, attributes: nil) {
                throw ZipError.writeFailed(entry.name)
            }
            extracted += 1
        }

        guard extracted > 0 else { throw ZipError.appDirectoryNotFound }
    }

    // MARK: - 条目解压

    private static func extractEntry(_ entry: ZipInspector.DetailedEntry,
                                     from ipaURL: URL) throws -> Data {
        guard entry.compressedSize <= 0xFFFF_FFFF, entry.uncompressedSize <= 0xFFFF_FFFF else {
            throw ZipError.unsupportedCompression(entry.name)
        }
        guard let handle = FileHandle(forReadingAtPath: ipaURL.path) else {
            throw ZipError.entryCorrupted(entry.name)
        }
        defer { try? handle.close() }

        // 读取本地文件头, 拿到真实的数据起始偏移
        handle.seek(toFileOffset: entry.localHeaderOffset)
        let header = handle.readData(ofLength: 30)
        guard header.count == 30, header.u32At(0) == 0x0403_4B50 else {
            throw ZipError.entryCorrupted(entry.name)
        }
        let localNameLength = Int(header.u16At(26))
        let localExtraLength = Int(header.u16At(28))
        let dataOffset = Int(entry.localHeaderOffset) + 30 + localNameLength + localExtraLength

        guard entry.compressedSize > 0 else {
            // 空文件 (目录占位或零字节文件)
            if entry.compressionMethod == 0, entry.uncompressedSize == 0 {
                return Data()
            }
            throw ZipError.entryCorrupted(entry.name)
        }

        handle.seek(toFileOffset: UInt64(dataOffset))
        let compressed = handle.readData(ofLength: Int(entry.compressedSize))
        guard compressed.count == Int(entry.compressedSize) else {
            throw ZipError.entryCorrupted(entry.name)
        }

        let output: Data
        switch entry.compressionMethod {
        case 0:
            output = compressed
        case 8:
            output = try inflate(compressed, expectedSize: entry.uncompressedSize, entryName: entry.name)
        default:
            throw ZipError.unsupportedCompression(entry.name)
        }

        guard UInt32(crc32(output)) == entry.crc32 else {
            throw ZipError.checksumMismatch(entry.name)
        }
        return output
    }

    /// 拒绝绝对路径与路径穿越, 防止解包逃出目标目录。
    private static func validateRelativePath(_ relativePath: String, entryName: String) throws {
        guard !relativePath.hasPrefix("/"), !relativePath.contains("\\") else {
            throw ZipError.entryCorrupted(entryName)
        }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty, !components.contains("..") else {
            throw ZipError.entryCorrupted(entryName)
        }
    }

    // MARK: - 流式解压 (DEFLATE)

    /// COMPRESSION_STREAM_FLAG_END_OF_INPUT 的数值 (0x01)。部分 SDK 版本中
    /// 该常量以 CF_OPTIONS 声明, Swift 侧无法直接作为全局常量引用, 因此自持数值。
    private static let flagEndOfInput: Int32 = 0x01

    /// Apple 的 COMPRESSION_ZLIB 即原始 DEFLATE (无 zlib 头), 与 ZIP 条目一致。
    /// 流式处理, 输出超出声明大小时立即中止, 防御解压炸弹。
    private static func inflate(_ compressed: Data,
                                expectedSize: UInt64,
                                entryName: String) throws -> Data {
        let source = [UInt8](compressed)
        let outputCapacity = 1024 * 1024
        var outputBuffer = [UInt8](repeating: 0, count: outputCapacity)
        var output = Data()
        let sizeLimit = Int64(expectedSize)

        // compression_stream 是导入的 C 结构体, 没有空初始化器 (指针字段不可为 nil)。
        // 分配一块流结构内存, 以其占位值创建局部变量, 全部字段随后由
        // compression_stream_init 初始化。
        let streamPointer = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPointer.deallocate() }
        var stream = streamPointer.pointee
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
                == COMPRESSION_STATUS_OK else {
            throw ZipError.decompressionFailed(entryName)
        }
        defer { compression_stream_destroy(&stream) }

        try source.withUnsafeBufferPointer { sourceBuffer in
            guard let sourceBase = sourceBuffer.baseAddress else {
                throw ZipError.decompressionFailed(entryName)
            }
            stream.src_ptr = sourceBase
            stream.src_size = source.count

            var finished = false
            while !finished {
                try outputBuffer.withUnsafeMutableBufferPointer { buffer in
                    stream.dst_ptr = buffer.baseAddress!
                    stream.dst_size = buffer.count
                    let status = compression_stream_process(&stream, Self.flagEndOfInput)
                    let produced = buffer.count - stream.dst_size
                    if produced > 0 {
                        output.append(contentsOf: buffer[0..<produced])
                        if Int64(output.count) > sizeLimit {
                            throw ZipError.decompressionFailed(entryName)
                        }
                    }
                    switch status {
                    case COMPRESSION_STATUS_OK:
                        break
                    case COMPRESSION_STATUS_END:
                        finished = true
                    default:
                        throw ZipError.decompressionFailed(entryName)
                    }
                }
            }
        }

        guard output.count == Int(expectedSize) else {
            throw ZipError.decompressionFailed(entryName)
        }
        return output
    }

    // MARK: - CRC32

    private static let crcTable: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var value = UInt32(index)
            for _ in 0..<8 {
                value = (value & 1) != 0 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
            }
            return value
        }
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var checksum: UInt32 = 0xFFFF_FFFF
        var chunkStart = data.startIndex
        let endIndex = data.endIndex
        while chunkStart < endIndex {
            let chunkEnd = data.index(chunkStart, offsetBy: 4096, limitedBy: endIndex) ?? endIndex
            for byte in data[chunkStart..<chunkEnd] {
                checksum = crcTable[Int((checksum ^ UInt32(byte)) & 0xFF)] ^ (checksum >> 8)
            }
            chunkStart = chunkEnd
        }
        return checksum ^ 0xFFFF_FFFF
    }
}

private extension Data {
    func u16At(_ offset: Int) -> UInt16 {
        UInt16(self[startIndex + offset]) | (UInt16(self[startIndex + offset + 1]) << 8)
    }

    func u32At(_ offset: Int) -> UInt32 {
        UInt32(self[startIndex + offset])
            | (UInt32(self[startIndex + offset + 1]) << 8)
            | (UInt32(self[startIndex + offset + 2]) << 16)
            | (UInt32(self[startIndex + offset + 3]) << 24)
    }
}
