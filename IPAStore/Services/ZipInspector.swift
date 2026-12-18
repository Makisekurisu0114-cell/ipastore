import Foundation

/// 纯 Foundation 实现的 ZIP 中央目录解析器。
/// 下载完成后用于校验 IPA 文件确实是合法 ZIP, 且包含 Payload/*.app 应用包,
/// 避免把损坏或伪造的文件交给 iDroid 安装。
enum ZipInspector {

    struct Entry {
        let name: String
        let compressedSize: UInt64
        let uncompressedSize: UInt64
    }

    /// 中央目录条目的完整信息, 供解压器使用。
    struct DetailedEntry {
        let name: String
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let crc32: UInt32
        let compressionMethod: UInt16
        let localHeaderOffset: UInt64
    }

    enum ZipError: LocalizedError {
        case notAZipFile
        case centralDirectoryNotFound
        case centralDirectoryCorrupted
        case noAppBundle

        var errorDescription: String? {
            switch self {
            case .notAZipFile:
                return "文件不是有效的 ZIP/IPA 文件"
            case .centralDirectoryNotFound:
                return "ZIP 中央目录缺失, 文件可能已损坏或不完整"
            case .centralDirectoryCorrupted:
                return "ZIP 中央目录解析失败, 文件可能已损坏或不完整"
            case .noAppBundle:
                return "IPA 中未找到 Payload/*.app 应用包, 不是有效的 iOS 应用包"
            }
        }
    }

    /// EOCD 结束记录 + 最长注释, 读取文件尾部时的上限。
    private static let tailReadLength = 65557
    /// 中央目录读取上限, 防御异常文件占用过多内存。
    private static let centralDirectoryReadLimit: UInt64 = 64 * 1024 * 1024

    // MARK: - 对外接口

    /// 列出 ZIP 内全部条目名称与大小。
    static func entries(at url: URL) throws -> [Entry] {
        try detailedEntries(at: url).map {
            Entry(name: $0.name,
                  compressedSize: $0.compressedSize,
                  uncompressedSize: $0.uncompressedSize)
        }
    }

    /// 列出 ZIP 内全部条目的完整信息 (含 CRC32、压缩方式与本地头偏移)。
    static func detailedEntries(at url: URL) throws -> [DetailedEntry] {
        let bytes = try readCentralDirectoryBytes(at: url)
        return try parseCentralDirectory(bytes)
    }

    /// 校验 IPA 结构, 返回其中应用包目录 (形如 "Payload/Example.app")。
    /// 校验失败时抛出带说明的错误。
    static func validateIPA(at url: URL) throws -> String {
        let entries = try entries(at: url)
        var appDirectories = Set<String>()
        var hasInfoPlist = false

        for entry in entries {
            let name = entry.name
            guard name.hasPrefix("Payload/") else { continue }
            let components = name.split(separator: "/", omittingEmptySubsequences: true)
            guard components.count >= 2 else { continue }
            let bundleDirectory = String(components[1])
            if bundleDirectory.hasSuffix(".app") {
                appDirectories.insert(bundleDirectory)
                if components.count >= 3, components[2] == "Info.plist" {
                    hasInfoPlist = true
                }
            }
        }

        guard !appDirectories.isEmpty, hasInfoPlist else {
            throw ZipError.noAppBundle
        }
        let directory = appDirectories.sorted().first!
        return "Payload/\(directory)"
    }

    // MARK: - 内部实现

    /// 读取中央目录的原始字节。
    private static func readCentralDirectoryBytes(at url: URL) throws -> Data {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path),
              let handle = FileHandle(forReadingAtPath: url.path) else {
            throw ZipError.notAZipFile
        }
        defer { try? handle.close() }

        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
        guard fileSize >= 22 else { throw ZipError.notAZipFile }

        // 读取文件尾部, 向前搜索 EOCD (End Of Central Directory) 记录。
        let tailOffset = fileSize > UInt64(tailReadLength) ? fileSize - UInt64(tailReadLength) : 0
        let tailLength = Int(fileSize - tailOffset)
        guard let tailData = readChunk(handle: handle, offset: tailOffset, length: tailLength) else {
            throw ZipError.centralDirectoryNotFound
        }
        let tail = [UInt8](tailData)

        guard let eocd = findEndOfCentralDirectory(in: tail) else {
            throw ZipError.centralDirectoryNotFound
        }

        var reader = ByteReader(tail, offset: eocd.offset)
        reader.skip(4) // 签名
        reader.skip(2) // 当前磁盘号
        reader.skip(2) // 中央目录起始磁盘号
        reader.skip(2) // 本磁盘上的条目数
        var totalEntries = UInt64(reader.u16())
        var centralDirectorySize = UInt64(reader.u32())
        var centralDirectoryOffset = UInt64(reader.u32())

        // Zip64: EOCD 中字段为上限值时, 从 Zip64 EOCD 记录读取真实值。
        if centralDirectoryOffset == 0xFFFFFFFF || centralDirectorySize == 0xFFFFFFFF || totalEntries == 0xFFFF {
            if let zip64 = findZip64EndOfCentralDirectory(in: tail, eocdOffset: eocd.offset) {
                var zip64Reader = ByteReader(tail, offset: zip64)
                zip64Reader.skip(4) // 签名
                zip64Reader.skip(8) // 记录大小
                zip64Reader.skip(2) // 创建版本
                zip64Reader.skip(2) // 需要版本
                zip64Reader.skip(4) // 当前磁盘号
                zip64Reader.skip(4) // 中央目录起始磁盘号
                totalEntries = zip64Reader.u64()
                zip64Reader.skip(8) // 本磁盘条目数
                centralDirectorySize = zip64Reader.u64()
                centralDirectoryOffset = zip64Reader.u64()
            } else {
                throw ZipError.centralDirectoryCorrupted
            }
        }

        guard centralDirectorySize > 0, centralDirectorySize <= centralDirectoryReadLimit,
              centralDirectoryOffset + centralDirectorySize <= fileSize else {
            throw ZipError.centralDirectoryCorrupted
        }

        guard let directoryData = readChunk(handle: handle, offset: centralDirectoryOffset,
                                            length: Int(centralDirectorySize)) else {
            throw ZipError.centralDirectoryCorrupted
        }
        return directoryData
    }

    /// 从指定偏移读取定长数据块。
    private static func readChunk(handle: FileHandle, offset: UInt64, length: Int) -> Data? {
        handle.seek(toFileOffset: offset)
        let data = handle.readData(ofLength: length)
        return data.count == length ? data : nil
    }

    /// 在尾部数据中定位 EOCD 记录, 返回其字节偏移。
    private static func findEndOfCentralDirectory(in tail: [UInt8]) -> (offset: Int, size: Int)? {
        guard tail.count >= 22 else { return nil }
        // EOCD 最短 22 字节, 从末尾向前搜索签名 0x06054b50。
        for i in stride(from: tail.count - 22, through: 0, by: -1) {
            guard tail[i] == 0x50, tail[i + 1] == 0x4B, tail[i + 2] == 0x05, tail[i + 3] == 0x06 else { continue }
            // 校验注释长度与剩余字节一致, 避免误匹配注释中的同名数据。
            let commentLength = Int(tail[i + 20]) | (Int(tail[i + 21]) << 8)
            if tail.count - (i + 22) == commentLength {
                return (i, 22 + commentLength)
            }
        }
        return nil
    }

    /// 定位 Zip64 EOCD 记录 (紧跟在 EOCD 之前的定位器指向它)。
    private static func findZip64EndOfCentralDirectory(in tail: [UInt8], eocdOffset: Int) -> Int? {
        // Zip64 定位器固定 20 字节, 紧贴 EOCD。
        guard eocdOffset >= 20 else { return nil }
        let locatorOffset = eocdOffset - 20
        guard tail[locatorOffset] == 0x50, tail[locatorOffset + 1] == 0x4B,
              tail[locatorOffset + 2] == 0x06, tail[locatorOffset + 3] == 0x07 else { return nil }

        var reader = ByteReader(tail, offset: locatorOffset + 4)
        reader.skip(4) // Zip64 EOCD 所在磁盘号
        let zip64EOCDOffset = reader.u64() // Zip64 EOCD 记录在文件中的绝对偏移
        // 定位器位于尾部窗口内, 但 Zip64 EOCD 本身可能位于窗口之前, 此时无法处理。
        guard Int(zip64EOCDOffset) >= 0, Int(zip64EOCDOffset) + 56 <= tail.count else { return nil }
        guard tail[Int(zip64EOCDOffset)] == 0x50, tail[Int(zip64EOCDOffset) + 1] == 0x4B,
              tail[Int(zip64EOCDOffset) + 2] == 0x06, tail[Int(zip64EOCDOffset) + 3] == 0x06 else { return nil }
        return Int(zip64EOCDOffset)
    }

    /// 解析中央目录字节, 产出条目列表。
    private static func parseCentralDirectory(_ data: Data) throws -> [DetailedEntry] {
        let bytes = [UInt8](data)
        var entries: [DetailedEntry] = []
        var reader = ByteReader(bytes)

        while reader.offset + 46 <= bytes.count {
            guard reader.u32() == 0x02014B50 else {
                if entries.isEmpty { throw ZipError.centralDirectoryCorrupted }
                break // 中央目录结束后出现无关数据, 停止解析
            }
            reader.skip(2)  // 创建版本
            reader.skip(2)  // 需要版本
            reader.skip(2)  // 通用标志位
            let compressionMethod = reader.u16()
            reader.skip(2)  // 修改时间
            reader.skip(2)  // 修改日期
            let crc = reader.u32()
            let compressedSize = UInt64(reader.u32())
            let uncompressedSize = UInt64(reader.u32())
            let nameLength = Int(reader.u16())
            let extraLength = Int(reader.u16())
            let commentLength = Int(reader.u16())
            reader.skip(2)  // 文件磁盘起始号
            reader.skip(2)  // 内部属性
            reader.skip(4)  // 外部属性
            let localHeaderOffset = UInt64(reader.u32())

            guard reader.offset + nameLength + extraLength + commentLength <= bytes.count else {
                throw ZipError.centralDirectoryCorrupted
            }
            let nameBytes = bytes[reader.offset..<(reader.offset + nameLength)]
            let name = String(decoding: nameBytes, as: UTF8.self)
            reader.skip(nameLength + extraLength + commentLength)

            entries.append(DetailedEntry(name: name,
                                         compressedSize: compressedSize,
                                         uncompressedSize: uncompressedSize,
                                         crc32: crc,
                                         compressionMethod: compressionMethod,
                                         localHeaderOffset: localHeaderOffset))
        }

        guard !entries.isEmpty else { throw ZipError.centralDirectoryCorrupted }
        return entries
    }
}

/// 中央目录字节的小端读取器。
struct ByteReader {
    let bytes: [UInt8]
    var offset: Int

    init(_ bytes: [UInt8], offset: Int = 0) {
        self.bytes = bytes
        self.offset = offset
    }

    mutating func skip(_ count: Int) {
        offset += count
    }

    mutating func u16() -> UInt16 {
        let value = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        offset += 2
        return value
    }

    mutating func u32() -> UInt32 {
        let value = UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
        offset += 4
        return value
    }

    mutating func u64() -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(bytes[offset + i]) << (8 * i)
        }
        offset += 8
        return value
    }
}
