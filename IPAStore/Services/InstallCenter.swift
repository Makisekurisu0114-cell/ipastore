import Foundation

/// 一份已准备安装的 IPA 的登记记录。
/// iDroid 运行环境无需签名与 Apple ID, 安装链路是:
/// 订阅源下载 IPA -> 本类校验归档到安装收件箱 -> 用户通过系统分享面板把 IPA
/// 分享给 iDroid (iDroid Assistant), 由 iDroid 内置安装器解包安装到主屏幕。
struct IPARecord: Codable {
    enum Status: String, Codable {
        /// 已入收件箱, 等待分享给 iDroid。
        case ready
        /// 已经通过分享面板交给系统处理。
        case shared
    }

    let id: UUID
    let bundleIdentifier: String
    let appName: String
    let version: String
    let sourceName: String
    /// 收件箱内的文件名 (不存绝对路径, 避免应用容器路径变化导致失效)。
    let fileName: String
    let preparedAt: Date
    var status: Status

    var ipaURL: URL {
        AppPaths.installInbox.appendingPathComponent(fileName, isDirectory: false)
    }
}

/// 安装中枢。负责把下载完成并通过校验的 IPA 归档、登记、供分享安装。
final class InstallCenter {

    static let shared = InstallCenter()

    private(set) var records: [IPARecord] = []

    init() {
        loadFromDisk()
    }

    /// 把一份 IPA 移入安装收件箱并登记。文件来源通常是下载完成的临时产物。
    @discardableResult
    func prepareInstall(ipaAt url: URL,
                        appName: String,
                        bundleIdentifier: String,
                        version: String,
                        sourceName: String) throws -> IPARecord {
        try AppPaths.ensureDirectories()

        let baseName = Formatters.sanitizeFilename("\(appName)-\(version)")
        let fileName = baseName + ".ipa"
        let destination = AppPaths.installInbox.appendingPathComponent(fileName, isDirectory: false)

        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: url, to: destination)

        let record = IPARecord(id: UUID(),
                               bundleIdentifier: bundleIdentifier,
                               appName: appName,
                               version: version,
                               sourceName: sourceName,
                               fileName: fileName,
                               preparedAt: Date(),
                               status: .ready)
        records.insert(record, at: 0)
        saveToDisk()
        return record
    }

    /// 用户已在分享面板中把 IPA 交给 iDroid 处理。
    func markShared(_ record: IPARecord) {
        guard let index = records.firstIndex(where: { $0.id == record.id }) else { return }
        records[index].status = .shared
        saveToDisk()
    }

    /// 删除一条登记记录, 同时清理收件箱中的 IPA 文件。
    func removeRecord(_ record: IPARecord) {
        try? FileManager.default.removeItem(at: record.ipaURL)
        records.removeAll { $0.id == record.id }
        saveToDisk()
    }

    // MARK: - 持久化

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: AppPaths.recordsFile) else { return }
        let decoder = PropertyListDecoder()
        if let loaded = try? decoder.decode([IPARecord].self, from: data) {
            records = loaded
        }
    }

    private func saveToDisk() {
        let encoder = PropertyListEncoder()
        if let data = try? encoder.encode(records) {
            try? data.write(to: AppPaths.recordsFile, options: .atomic)
        }
    }
}
